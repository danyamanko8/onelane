# frozen_string_literal: true

RSpec.describe Onelane::Batch do
  let(:broker) { build_broker }

  before do
    Onelane.broker = broker
    stub_const("ImportJob", Class.new { include Onelane::Job })
    stub_const("ReportJob", Class.new { include Onelane::Job })
  end

  def claim = broker.claim(worker: "w1")

  def import(*rows, on_success: [ReportJob, 42])
    Onelane.batch(on_success:) { rows.each { |row| ImportJob.perform_async(row) } }
  end

  it "enqueues the last job when all the others have completed", :aggregate_failures do
    last = import(1, 2)
    first = claim
    second = claim

    broker.complete(first)
    expect(claim).to be_nil
    broker.complete(second)
    expect(claim).to have_attributes(id: last, job_class: "ReportJob", args: [42])
  end

  it "waits for the retries", :aggregate_failures do
    import(1)
    broker.fail(claim, error: "boom", retry_in: 0)
    again = claim

    expect(again.job_class).to eq("ImportJob")
    broker.complete(again)
    expect(claim.job_class).to eq("ReportJob")
  end

  it "waits for a dead job until somebody retries it", :aggregate_failures do
    Onelane.batch(on_success: [ReportJob]) { ImportJob.set(max_attempts: 1).perform_async }
    dead = claim
    broker.fail(dead, error: "boom", retry_in: 0)
    expect(claim).to be_nil

    broker.retry(dead.id)
    broker.complete(claim)
    expect(claim.job_class).to eq("ReportJob")
  end

  it "runs the last job at once when the batch is empty" do
    import

    expect(claim.job_class).to eq("ReportJob")
  end

  it "does not wait for a job that was ignored as a duplicate", :aggregate_failures do
    Onelane.batch(on_success: [ReportJob]) { 2.times { ImportJob.set(unique_for: 60).perform_async(1) } }
    broker.complete(claim)

    expect(claim.job_class).to eq("ReportJob")
  end

  it "does not wait for a job that expired" do
    Onelane.batch(on_success: [ReportJob]) { ImportJob.set(expires_in: 0.01).perform_async }
    sleep 0.02

    expect(claim.job_class).to eq("ReportJob")
  end

  it "takes options for the last job" do
    import(on_success: [ReportJob.set(queue: "low"), 42])

    expect(broker.claim(worker: "w1", queues: ["low"])).to have_attributes(args: [42])
  end

  it "respects the delay of the last job" do
    import(on_success: [ReportJob.set(delay: 60), 42])

    expect(broker.list("scheduled")).to contain_exactly(
      have_attributes(job_class: "ReportJob", run_at: be_within(2).of(Time.now + 60))
    )
  end

  it "is kept while its jobs make progress", :aggregate_failures do
    import(1, 2)
    batch = redis.call("KEYS", "{#{namespace}}:batch:*").first
    redis.call("EXPIRE", batch, 5)
    broker.complete(claim)

    expect(redis.call("TTL", batch)).to be > 5
  end

  it "ignores jobs of a batch that is gone", :aggregate_failures do
    import(1, 2)
    redis.call("DEL", redis.call("KEYS", "{#{namespace}}:batch:*").first)
    2.times { expect(broker.complete(claim)).to be(true) }

    expect(redis.call("KEYS", "{#{namespace}}:batch:*")).to be_empty
  end

  it "stores nothing when the block fails", :aggregate_failures do
    expect do
      Onelane.batch(on_success: [ReportJob]) do
        ImportJob.perform_async(1)
        raise "boom"
      end
    end.to raise_error("boom")

    expect(broker.stats["pending"]).to eq(0)
    expect(ImportJob.perform_async(1)).to be_a(String)
    expect(broker.stats["pending"]).to eq(1)
  end

  it "refuses a batch in a batch" do
    expect { Onelane.batch(on_success: [ReportJob]) { import(1) } }.to raise_error(Onelane::Error, /nested/)
  end
end
