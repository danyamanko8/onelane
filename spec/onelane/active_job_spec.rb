# frozen_string_literal: true

require "onelane/active_job"

RSpec.describe ActiveJob::QueueAdapters::OnelaneAdapter do
  let(:broker) { build_broker }

  before do
    Onelane.broker = broker
    ActiveJob::Base.logger = nil
    stub_const("ExampleJob", Class.new(ActiveJob::Base) do
      extend Onelane::Lanes

      self.queue_adapter = :onelane
      queue_as :low
      lane { |account_id| "account:#{account_id}" }
      retry_on(ArgumentError, wait: 0, attempts: 3)

      define_method(:perform) { |_account_id| raise ArgumentError if executions < 2 }
    end)
  end

  it "stores the job with its queue and lanes" do
    job = ExampleJob.perform_later(42)

    expect(broker.find(job.provider_job_id)).to have_attributes(name: "ExampleJob", queue: "low", lanes: ["account:42"])
  end

  it "keeps a job for later" do
    job = ExampleJob.set(wait: 60).perform_later(42)

    expect(broker.find(job.provider_job_id)).to have_attributes(
      status: "scheduled", run_at: be_within(2).of(Time.now + 60)
    )
  end

  it "supports retry_on, and a job that ran twice is retried once", :aggregate_failures do
    job = ExampleJob.perform_later(42)
    first = broker.claim(worker: "w1", queues: ["low"])
    2.times { Onelane::Performer.new.call(first) }
    broker.complete(first)

    expect(broker.list("pending").map(&:id)).to eq(["#{job.job_id}-1"])
  end
end
