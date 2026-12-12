# frozen_string_literal: true

RSpec.describe Onelane::Broker do
  subject(:broker) { build_broker }

  def claim(*queues) = broker.claim(worker: "w1", queues: queues.empty? ? ["default"] : queues)

  describe "#enqueue" do
    it "stores the job with everything the client sent" do
      id = enqueue(broker, "SendMail", args: ["a@example.com"], lanes: %w[mail], queue: "low", max_attempts: 3)

      expect(broker.find(id)).to have_attributes(
        job_class: "SendMail", args: ["a@example.com"], lanes: %w[mail], queue: "low",
        status: "pending", attempts: 0, max_attempts: 3
      )
    end

    it "ignores a second job with the same id", :aggregate_failures do
      first, second = [1, 2].map { |number| Onelane::Request.new(id: "order-1", job_class: "SendMail", args: [number]) }

      expect([broker.enqueue(first), broker.enqueue(second)]).to eq([true, false])
      expect(broker.find("order-1").args).to eq([1])
      expect(broker.stats).to include("pending" => 1)
    end

    it "keeps a delayed job aside until its time", :aggregate_failures do
      id = enqueue(broker, delay: 0.2)

      expect(broker.find(id).status).to eq("scheduled")
      expect(claim).to be_nil
      sleep 0.25
      expect(claim).to have_attributes(id:, run_at: nil)
    end
  end

  describe "#claim" do
    it "returns nil when the queue is empty" do
      expect(claim).to be_nil
    end

    it "hands out jobs in the order they were enqueued" do
      ids = Array.new(3) { enqueue(broker) }

      expect(Array.new(3) { claim.id }).to eq(ids)
    end

    it "marks the job as taken", :aggregate_failures do
      enqueue(broker, lanes: %w[a b])

      expect(claim).to have_attributes(status: "processing", attempts: 1, worker: "w1")
      expect(broker.stats).to include("pending" => 0, "processing" => 1)
      expect(broker.busy_lanes).to eq(%w[a b])
    end

    it "skips a job whose lane is held and takes the next free one" do
      enqueue(broker, lanes: %w[hotel])
      enqueue(broker, lanes: %w[hotel payment])
      free = enqueue(broker, lanes: %w[flight])
      claim

      expect(claim.id).to eq(free)
    end

    it "does not let a later job overtake a waiting one that shares a lane" do
      enqueue(broker, lanes: %w[a])
      enqueue(broker, lanes: %w[a b])
      enqueue(broker, lanes: %w[b])
      claim

      expect(claim).to be_nil
    end

    it "gives the lanes back when the job is done" do
      enqueue(broker, lanes: %w[a])
      second = enqueue(broker, lanes: %w[a])
      broker.complete(claim)

      expect(claim.id).to eq(second)
    end

    it "finds a free job behind any number of blocked ones" do
      enqueue(broker, lanes: %w[busy])
      claim
      2_000.times { enqueue(broker, lanes: %w[busy]) }
      free = enqueue(broker, lanes: %w[free])

      expect(claim.id).to eq(free)
    end
  end

  describe "queues" do
    it "serves the queues in the given order and no others", :aggregate_failures do
      low = enqueue(broker, queue: "low")
      high = enqueue(broker, queue: "high")
      enqueue(broker, queue: "other")

      expect([claim("high", "low").id, claim("high", "low").id]).to eq([high, low])
      expect(claim("high", "low")).to be_nil
    end

    it "keeps the order of a lane across queues", :aggregate_failures do
      first = enqueue(broker, queue: "low", lanes: %w[a])
      second = enqueue(broker, queue: "high", lanes: %w[a])

      expect(claim("high")).to be_nil
      broker.complete(claim("low").tap { |job| expect(job.id).to eq(first) })
      expect(claim("high").id).to eq(second)
    end

    it "tells how many jobs are ready and how long the first one has been", :aggregate_failures do
      2.times { enqueue(broker, lanes: %w[a]) }
      enqueue(broker, queue: "low")
      sleep 0.05

      expect(broker.queues).to match("default" => { "ready" => 1, "wait" => be_between(0.04, 2) },
                                     "low" => { "ready" => 1, "wait" => be_between(0.04, 2) })
    end
  end

  describe "#complete" do
    it "keeps the finished job for a while", :aggregate_failures do
      broker = build_broker(keep_completed: 100)
      id = enqueue(broker, lanes: %w[a])

      expect(broker.complete(broker.claim(worker: "w1"))).to be(true)
      expect(broker.find(id)).to have_attributes(status: "completed", worker: nil, finished_at: be_a(Time))
      expect(broker.stats).to include("processing" => 0, "completed" => 1)
      expect(broker.busy_lanes).to be_empty
      expect(redis.call("TTL", "{#{namespace}}:job:#{id}")).to be_within(5).of(100)
    end
  end

  describe "#fail" do
    it "schedules the next attempt", :aggregate_failures do
      id = enqueue(broker, lanes: %w[a])

      expect(broker.fail(claim, error: "boom", retry_in: 60)).to eq("scheduled")
      expect(broker.find(id)).to have_attributes(status: "scheduled", error: "boom", attempts: 1)
      expect(broker.stats).to include("scheduled" => 1, "failed" => 1)
      expect(broker.busy_lanes).to be_empty
    end

    it "puts the job aside as dead after the last attempt", :aggregate_failures do
      id = enqueue(broker, max_attempts: 2)

      expect(broker.fail(claim, error: "one", retry_in: 0)).to eq("scheduled")
      expect(broker.fail(claim, error: "two", retry_in: 0)).to eq("dead")
      expect(broker.list("dead")).to contain_exactly(have_attributes(id:, error: "two", attempts: 2))
      expect(claim).to be_nil
    end
  end

  describe "#list" do
    it "shows the latest dead job first" do
      ids = Array.new(2) { enqueue(broker, max_attempts: 1) }
      2.times { broker.fail(claim, error: "boom", retry_in: 0) }

      expect(broker.list("dead").map(&:id)).to eq(ids.reverse)
    end
  end

  describe "#retry" do
    it "gives a dead job a new set of attempts", :aggregate_failures do
      id = enqueue(broker, max_attempts: 1)
      broker.fail(claim, error: "boom", retry_in: 0)

      expect(broker.retry(id)).to be(true)
      expect(redis.call("TTL", "{#{namespace}}:job:#{id}")).to eq(-1)
      expect(claim).to have_attributes(id:, attempts: 1, error: nil)
    end

    it "refuses a job that is not dead" do
      expect(broker.retry(enqueue(broker))).to be(false)
    end
  end

  describe "#release" do
    it "puts the job before one of the same lane that became ready meanwhile", :aggregate_failures do
      first = enqueue(broker, lanes: %w[a])
      second = enqueue(broker, lanes: %w[a b])
      broker.release(claim)

      expect(claim.id).to eq(first)
      expect(claim).to be_nil
      broker.complete(broker.find(first))
      expect(claim.id).to eq(second)
    end

    it "returns the job to its old place without counting the attempt", :aggregate_failures do
      first = enqueue(broker)
      enqueue(broker)

      expect(broker.release(claim)).to be(true)
      expect(claim).to have_attributes(id: first, attempts: 1)
    end
  end

  describe "leases" do
    subject(:broker) { build_broker(lease: 0.2) }

    it "takes a job back when its worker stopped renewing the lease", :aggregate_failures do
      id = enqueue(broker, lanes: %w[a])
      claim
      expect(broker.reap).to be_empty
      sleep 0.25

      expect(broker.reap).to eq([id])
      expect(claim).to have_attributes(id:, attempts: 2)
    end

    it "keeps a job whose lease is renewed" do
      enqueue(broker)
      job = claim
      3.times do
        sleep 0.1
        broker.extend_leases([job])
      end

      expect(broker.reap).to be_empty
    end

    it "does not let the previous owner settle a job that was taken over", :aggregate_failures do
      id = enqueue(broker, lanes: %w[a])
      stale = claim
      sleep 0.25
      broker.reap
      claim

      expect(broker.extend_leases([stale])).to eq([id])
      expect([broker.complete(stale), broker.release(stale)]).to eq([false, false])
      expect(broker.fail(stale, error: "late", retry_in: 0)).to be_nil
      expect(broker.stats).to include("processing" => 1)
      expect(broker.busy_lanes).to eq(%w[a])
    end

    it "gives up on a job that kills its worker every time" do
      id = enqueue(broker, max_attempts: 1)
      claim
      sleep 0.25
      broker.reap

      expect(broker.find(id)).to have_attributes(status: "dead", error: /stopped responding/)
    end
  end

  describe "when the server has closed an idle connection" do
    subject(:broker) { described_class.connect(url: TEST_REDIS_URL, namespace:, pool_size: 1) }

    def connections = redis.call("CLIENT", "LIST").scan(/^id=(\d+)/).flatten

    def close_connection
      redis.call("PING")
      before = connections
      broker.stats
      (connections - before).each { |id| redis.call("CLIENT", "KILL", "ID", id) }
    end

    it "stores a job" do
      close_connection

      expect(broker.find(enqueue(broker))).to have_attributes(status: "pending")
    end

    it "completes a job, so it does not run twice" do
      enqueue(broker)
      job = build_broker.claim(worker: "w1")
      close_connection

      expect(broker.complete(job)).to be(true)
    end

    it "does not repeat a claim, which could take a second job", :aggregate_failures do
      enqueue(build_broker)
      close_connection

      expect { claim }.to raise_error(RedisClient::ConnectionError)
      expect(claim).to be_a(Onelane::Record)
    end
  end

  it "loads its scripts again after Redis lost them" do
    id = enqueue(broker)
    redis.call("SCRIPT", "FLUSH")

    expect(claim.id).to eq(id)
  end
end
