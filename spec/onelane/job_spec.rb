# frozen_string_literal: true

RSpec.describe Onelane::Job do
  let(:broker) { build_broker }

  before { Onelane.broker = broker }

  def job_class(name = "ExampleJob", parent = Object, &body)
    stub_const(name, Class.new(parent) { include Onelane::Job }.tap { |job_class| job_class.class_eval(&body) if body })
  end

  def claim = broker.claim(worker: "w1")

  it "enqueues a job with the options of its class" do
    job_class do
      queue "low"
      max_attempts 3
      lane { |account_id, _| "account:#{account_id}" }
    end

    expect(broker.find(ExampleJob.perform_async(42, "full"))).to have_attributes(
      job_class: "ExampleJob", args: [42, "full"], queue: "low", max_attempts: 3, lanes: ["account:42"]
    )
  end

  it "lets one job have other options" do
    job_class { queue "low" }
    id = ExampleJob.set(id: "one", queue: "high", lanes: %w[a b]).perform_async

    expect(broker.find(id)).to have_attributes(id: "one", queue: "high", lanes: %w[a b])
  end

  it "passes the options on to subclasses, which can change them", :aggregate_failures do
    parent = job_class do
      queue "low"
      max_attempts 3
      lane { "shared" }
    end
    job_class("ChildJob", parent) { max_attempts 7 }

    expect(broker.find(ChildJob.perform_async)).to have_attributes(queue: "low", max_attempts: 7, lanes: ["shared"])
    expect(broker.find(ExampleJob.perform_async).max_attempts).to eq(3)
  end

  it "allows no lane and several lanes", :aggregate_failures do
    job_class { lane { |*names| names.empty? ? nil : names } }

    expect(broker.find(ExampleJob.perform_async).lanes).to eq([])
    expect(broker.find(ExampleJob.perform_async(1, 2)).lanes).to eq(%w[1 2])
  end

  it "enqueues for later", :aggregate_failures do
    job_class
    [ExampleJob.perform_in(60, 1), ExampleJob.perform_at(Time.now + 60, 1)].each do |id|
      expect(broker.find(id)).to have_attributes(status: "scheduled", run_at: be_within(2).of(Time.now + 60))
    end
    expect(broker.find(ExampleJob.perform_at(Time.now - 60)).status).to eq("pending")
  end

  describe "unique jobs" do
    before { job_class { unique_for 60 } }

    it "are ignored until the first one has finished", :aggregate_failures do
      expect(ExampleJob.perform_async(1)).to be_a(String)
      expect(ExampleJob.perform_async(1)).to be_nil
      expect(ExampleJob.perform_async(2)).to be_a(String)

      first = claim
      expect(ExampleJob.perform_async(1)).to be_nil
      broker.complete(first)
      expect(ExampleJob.perform_async(1)).to be_a(String)
    end

    it "stay unique between attempts, but not after the last one", :aggregate_failures do
      ExampleJob.set(max_attempts: 2).perform_async
      broker.fail(claim, error: "boom", retry_in: 0)
      expect(ExampleJob.perform_async).to be_nil

      broker.fail(claim, error: "boom", retry_in: 0)
      expect(ExampleJob.perform_async).to be_a(String)
    end

    it "are unique for a limited time" do
      ExampleJob.set(unique_for: 1).perform_async
      sleep 1.1

      expect(ExampleJob.perform_async).to be_a(String)
    end
  end

  describe "jobs that expire" do
    it "are dropped when they could not start in time", :aggregate_failures do
      job_class { expires_in 0.1 }
      late = ExampleJob.set(lanes: %w[a]).perform_async
      sleep 0.15
      fresh = ExampleJob.set(lanes: %w[a]).perform_async

      expect(claim.id).to eq(fresh)
      expect(broker.find(late).status).to eq("expired")
      expect(broker.stats).to include("expired" => 1, "pending" => 0)
    end

    it "count the time from the moment they should start" do
      job_class { expires_in 0.5 }
      id = ExampleJob.perform_in(0.3)
      sleep 0.4

      expect(claim&.id).to eq(id)
    end
  end

  describe "rate limits" do
    def claim_all = Array.new(20) { claim }.compact

    it "let only so many jobs start in a period", :aggregate_failures do
      job_class { rate_limit 3, per: 0.5 }
      ids = Array.new(7) { ExampleJob.perform_async }

      expect(claim_all.map(&:id)).to eq(ids[0, 3])
      expect(broker.stats).to include("pending" => 4)
      sleep 0.55
      expect(claim_all.map(&:id)).to eq(ids[3, 3])
      sleep 0.55
      expect(claim_all.map(&:id)).to eq(ids[6, 1])
    end

    it "let all jobs of a large limit go, although one claim wakes only some of them", :aggregate_failures do
      job_class { rate_limit 250, per: 1 }
      500.times { ExampleJob.perform_async }
      250.times { claim }
      expect(claim).to be_nil
      sleep 1.05

      expect(Array.new(250) { claim }.compact.size).to eq(250)
    end

    it "do not hold up other jobs" do
      job_class { rate_limit 1, per: 60 }
      3.times { ExampleJob.perform_async }
      other = enqueue(broker)

      expect(claim_all.map(&:id)).to include(other)
    end

    it "can be counted separately for each key" do
      job_class { rate_limit(1, per: 60) { |account_id| account_id } }
      [1, 1, 2].each { |account_id| ExampleJob.perform_async(account_id) }

      expect(claim_all.map(&:args)).to eq([[1], [2]])
    end

    it "keep the order of a lane" do
      job_class { rate_limit 1, per: 0.3 }
      ids = Array.new(3) { ExampleJob.set(lanes: %w[a]).perform_async }
      started = []
      eventually do
        claim&.then { |job| (started << job.id) && broker.complete(job) }
        started.size == 3
      end

      expect(started).to eq(ids)
    end
  end
end
