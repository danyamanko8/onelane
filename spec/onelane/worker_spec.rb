# frozen_string_literal: true

RSpec.describe Onelane::Worker do
  let(:broker) { build_broker }
  let(:jobs) { {} }
  let(:performer) { ->(job) { jobs.fetch(job.job_class).call(job) } }
  let(:backoff) { instance_double(Onelane::Backoff, delay: 0) }
  let(:worker) do
    described_class.new(broker:, performer:, logger: test_logger, name: "w1", concurrency: 2, poll_interval: 0.01,
                        backoff:)
  end

  after { worker.stop(timeout: 1) }

  def status(id) = broker.find(id).status

  it "performs a job with its payload" do
    received = Thread::Queue.new
    jobs["greet"] = ->(job) { received << job.args }
    id = enqueue(broker, "greet", args: ["Ada"])
    worker.start
    eventually { status(id) == "completed" }

    expect(received.pop(timeout: 1)).to eq(["Ada"])
  end

  it "retries a failed job until it succeeds" do
    jobs["flaky"] = ->(job) { raise "not yet" if job.attempts < 3 }
    id = enqueue(broker, "flaky")
    worker.start
    eventually { status(id) == "completed" }

    expect(broker.find(id)).to have_attributes(attempts: 3, error: nil)
  end

  it "gives up after the last attempt" do
    jobs["broken"] = ->(_) { raise ArgumentError, "bad input" }
    id = enqueue(broker, "broken", max_attempts: 2)
    worker.start
    eventually { status(id) == "dead" }

    expect(broker.find(id)).to have_attributes(attempts: 2, error: "ArgumentError: bad input")
  end

  it "survives errors that are not StandardError", :aggregate_failures do
    jobs["unfinished"] = ->(_) { raise NotImplementedError }
    jobs["fine"] = ->(_) {}
    broken = enqueue(broker, "unfinished", max_attempts: 1)
    fine = enqueue(broker, "fine")
    worker.start
    eventually { status(fine) == "completed" }

    expect(status(broken)).to eq("dead")
  end

  it "survives a job that calls exit" do
    jobs["quitter"] = ->(_) { exit 1 }
    id = enqueue(broker, "quitter", max_attempts: 1)
    worker.start
    eventually { status(id) == "dead" }

    expect(broker.find(id).error).to eq("SystemExit: exit")
  end

  it "survives an error message that is not text", :aggregate_failures do
    jobs["binary"] = ->(_) { raise "bytes \xFF".b }
    id = enqueue(broker, "binary", max_attempts: 1)
    worker.start
    eventually { status(id) == "dead" }

    expect(broker.find(id).error).to eq("RuntimeError: bytes \uFFFD")
    expect(log_events).to include("job.failed")
  end

  it "runs no more jobs at once than it has threads" do
    running = []
    peak = 0
    lock = Mutex.new
    jobs["slow"] = lambda do |job|
      lock.synchronize { peak = [peak, running.push(job.id).size].max }
      sleep 0.02
      lock.synchronize { running.delete(job.id) }
    end
    10.times { enqueue(broker, "slow") }
    worker.start
    eventually { broker.stats["completed"] == 10 }

    expect(peak).to eq(2)
  end

  it "keeps the lease of a job that runs longer than the lease" do
    short_lease = build_broker(lease: 0.3)
    allow(broker).to receive(:claim) { |**options| short_lease.claim(**options) }
    allow(broker).to receive_messages(lease: 0.3)
    allow(broker).to receive(:extend_leases) { |jobs| short_lease.extend_leases(jobs) }
    jobs["long"] = ->(_) { sleep 1 }
    id = enqueue(broker, "long")
    worker.start
    eventually { status(id) == "completed" }

    expect(broker.find(id).attempts).to eq(1)
  end

  it "takes no new jobs while paused", :aggregate_failures do
    jobs["fine"] = ->(_) {}
    worker.start
    worker.pause
    sleep 0.05
    id = enqueue(broker, "fine")
    sleep 0.1
    expect(status(id)).to eq("pending")

    worker.resume
    eventually { status(id) == "completed" }
  end

  describe "#stop" do
    it "lets the running job finish" do
      jobs["slow"] = ->(_) { sleep 0.2 }
      id = enqueue(broker, "slow")
      worker.start
      eventually { status(id) == "processing" }
      worker.stop(timeout: 5)

      expect(status(id)).to eq("completed")
    end

    it "hands back a job that does not finish in time", :aggregate_failures do
      jobs["endless"] = ->(_) { sleep }
      id = enqueue(broker, "endless", lanes: %w[a])
      worker.start
      eventually { status(id) == "processing" }
      worker.stop(timeout: 0.05)

      expect(broker.find(id)).to have_attributes(status: "pending", attempts: 0)
      expect(broker.busy_lanes).to be_empty
    end

    it "does not wait for idle threads" do
      worker.start
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      worker.stop(timeout: 10)

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at).to be < 1
    end
  end

  it "enqueues scheduled jobs" do
    Onelane.broker = broker
    stub_const("TickJob", Class.new { include Onelane::Job })
    jobs["TickJob"] = ->(_) {}
    schedule = Onelane::Schedule.new.tap { |entries| entries.add("* * * * * *", TickJob) }
    clock_worker = described_class.new(broker:, performer:, logger: test_logger, name: "w2", schedule:,
                                       poll_interval: 0.01).start
    eventually { broker.stats["completed"] >= 2 }
    clock_worker.stop(timeout: 1)

    expect(log_events).to include("schedule.enqueued")
  end

  it "waits for Redis to come back" do
    calls = 0
    allow(broker).to receive(:claim).and_wrap_original do |original, **options|
      raise RedisClient::CannotConnectError, "down" if (calls += 1) <= 3

      original.call(**options)
    end
    jobs["fine"] = ->(_) {}
    id = enqueue(broker, "fine")
    worker.start
    eventually { status(id) == "completed" }

    expect(log_events).to include("redis.unavailable", "job.completed")
  end
end
