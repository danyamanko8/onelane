# frozen_string_literal: true

# Many threads do everything that can happen to a job, in a random order, with a random set of
# lanes, queues and limits. Whatever happens, the promises of the queue have to hold.
RSpec.describe "Random events" do
  let(:broker) { build_broker(lease: 0.5) }
  let(:lock) { Mutex.new }
  let(:holders) { Hash.new { |hash, lane| hash[lane] = {} } }
  let(:conflicts) { [] }
  let(:random) { Random.new(RSpec.configuration.seed) }

  def enqueue_random_job
    options = { lanes: %w[a b c d].sample(random.rand(0..3), random:), queue: %w[high low].sample(random:),
                max_attempts: 100 }
    options[:delay] = random.rand * 0.2 if random.rand < 0.2
    options[:rate_limit] = { name: "r", limit: 5, per: 0.05 } if random.rand < 0.3
    enqueue(broker, **options)
  end

  # A lane is held until its job is settled, or until the lease of a crashed worker runs out.
  def hold(job, until_time)
    lock.synchronize do
      job.lanes.each do |lane|
        conflicts << [lane, job.id] if holders[lane].any? { |token, time| token != job.token && time > now }
        holders[lane] = { job.token => until_time }
      end
    end
  end

  def let_go(job) = lock.synchronize { job.lanes.each { |lane| holders[lane].delete(job.token) } }

  def settle(job, event)
    case event
    when :complete then broker.complete(job)
    when :fail then broker.fail(job, error: "boom", retry_in: 0.01)
    when :release then broker.release(job)
    end
  end

  def work(number)
    while unfinished?
      broker.reap
      claimed_after = now
      job = broker.claim(worker: "w#{number}", queues: random_queues) or next sleep(0.002)
      event = random_event
      hold(job, event == :crash ? claimed_after + broker.lease : Float::INFINITY)
      next if event == :crash

      sleep 0.001
      let_go(job)
      settle(job, event)
    end
  end

  def unfinished? = broker.stats.values_at("pending", "scheduled", "processing").sum.positive?

  def random_queues = %w[high low].shuffle

  def random_event = rand < 0.03 ? :crash : %i[complete complete complete fail release].sample

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  it "never share a lane, lose a job or leave one stuck", :aggregate_failures do
    ids = Array.new(400) { enqueue_random_job }
    threads = Array.new(8) { |number| Thread.new { work(number) } }
    Timeout.timeout(60) { threads.each(&:join) }

    expect(conflicts).to be_empty
    expect(ids.map { |id| broker.find(id).status }.tally).to eq("completed" => ids.size)
    expect(broker.busy_lanes).to be_empty
    leftovers = redis.call("KEYS", "{#{namespace}}:*").grep_v(/:(job:.*|counters|queues|starts:r)\z/)
    expect(leftovers).to be_empty
  end
end
