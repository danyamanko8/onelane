# frozen_string_literal: true

# Starts real worker processes and stops them the way a server or a crash would.
RSpec.describe "Worker processes" do
  let(:broker) { build_broker(lease: 1) }
  let(:pids) { [] }

  after do
    pids.each do |pid|
      Process.kill("KILL", pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end

  def start_worker(concurrency: 3, **environment)
    root = File.expand_path("../..", __dir__)
    command = ["ruby", "-I#{root}/lib", "#{root}/exe/onelane", "work", "-r", "#{root}/spec/support/process_jobs.rb",
               "-c", concurrency.to_s]
    pid = spawn({ "REDIS_URL" => TEST_REDIS_URL, "NAMESPACE" => namespace, **environment }, *command, out: File::NULL)
    pids << pid
    pid
  end

  def record(*args, **) = enqueue(broker, "RecordJob", args:, **)

  def results = redis.call("LRANGE", "{#{namespace}}:results", 0, -1)

  def status(id) = broker.find(id).status

  it "gives the job of a killed worker to another one", :aggregate_failures do
    id = record("a", 2, lanes: %w[a])
    victim = start_worker
    eventually(within: 15) { results == ["started:a"] }
    Process.kill("KILL", victim)
    start_worker
    eventually(within: 20) { status(id) == "completed" }

    expect(results).to eq(%w[started:a started:a finished:a])
    expect(broker.find(id).attempts).to eq(2)
    expect(broker.busy_lanes).to be_empty
  end

  it "finishes the running job on SIGTERM and exits cleanly", :aggregate_failures do
    id = record("a", 1)
    pid = start_worker(concurrency: 1)
    eventually(within: 15) { results.any? }
    later = record("b")
    Process.kill("TERM", pid)
    _, exit_status = Process.wait2(pid)

    expect(exit_status.exitstatus).to eq(0)
    expect([status(id), status(later)]).to eq(%w[completed pending])
  end

  it "takes no jobs between SIGTSTP and SIGUSR2", :aggregate_failures do
    first = record("a")
    pid = start_worker
    eventually(within: 15) { status(first) == "completed" }
    Process.kill("TSTP", pid)
    sleep 0.3
    second = record("b")
    sleep 0.3
    expect(status(second)).to eq("pending")

    Process.kill("USR2", pid)
    eventually { status(second) == "completed" }
  end

  it "performs jobs of Active Job when the application loads it after the gem" do
    job_data = { "job_class" => "RecordActiveJob", "job_id" => "1", "queue_name" => "default",
                 "arguments" => ["a"], "executions" => 0, "exception_executions" => {}, "locale" => "en" }
    id = enqueue(broker, "Onelane::ActiveJobWrapper", args: [job_data])
    start_worker("ACTIVE_JOB" => "1")
    eventually(within: 15) { status(id) != "pending" && results.size == 2 }

    expect(results).to eq(%w[started:a finished:a])
  end

  it "runs the jobs of one lane one by one and in order when several processes compete", :aggregate_failures do
    lanes = Array.new(200) { %w[a b c d].sample }
    lanes.each_with_index { |lane, number| record(number, lanes: [lane]) }
    3.times { start_worker }
    eventually(within: 30) { broker.stats["completed"] == lanes.size }

    lanes.each_with_index.group_by(&:first).each_value do |jobs|
      one_by_one = jobs.flat_map { |_, number| ["started:#{number}", "finished:#{number}"] }
      expect(results & one_by_one).to eq(one_by_one)
    end
    expect(results.size).to eq(lanes.size * 2)
  end
end
