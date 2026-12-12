# frozen_string_literal: true

RSpec.describe Onelane::Schedule do
  subject(:schedule) { described_class.new }

  let(:broker) { build_broker }

  before do
    Onelane.broker = broker
    stub_const("CleanUpJob", Class.new { include Onelane::Job })
  end

  def enqueue_due(from, to)
    schedule.enqueue_due(after: Time.utc(2026, 12, 1, *from), until_time: Time.utc(2026, 12, 1, *to))
  end

  it "enqueues a job when its time has come", :aggregate_failures do
    schedule.add("0 3 * * * UTC", CleanUpJob, 30)

    expect(enqueue_due([2, 59, 58], [2, 59, 59])).to be_empty
    expect(enqueue_due([2, 59, 59], [3, 0, 0]).size).to eq(1)
    expect(enqueue_due([3, 0, 0], [3, 0, 1])).to be_empty
    expect(broker.list("pending")).to contain_exactly(have_attributes(job_class: "CleanUpJob", args: [30]))
  end

  it "enqueues it once, however many workers there are", :aggregate_failures do
    schedule.add("0 3 * * * UTC", CleanUpJob)
    results = Array.new(5) { Thread.new { enqueue_due([2, 59, 59], [3, 0, 0]) } }.map(&:value)

    expect(results.flatten.size).to eq(1)
    expect(broker.stats["pending"]).to eq(1)
  end

  it "runs a job once when several of its times were missed" do
    schedule.add("* * * * * UTC", CleanUpJob)

    expect(enqueue_due([3, 0, 0], [3, 30, 0]).size).to eq(1)
  end

  it "understands time zones" do
    schedule.add("0 3 * * * Europe/Kyiv", CleanUpJob)

    expect(enqueue_due([0, 59, 59], [1, 0, 0]).size).to eq(1)
  end

  it "takes the name of a class that is loaded later" do
    schedule.add("0 3 * * * UTC", "LaterJob")
    stub_const("LaterJob", Class.new { include Onelane::Job })

    expect(enqueue_due([2, 59, 59], [3, 0, 0]).size).to eq(1)
  end

  it "finds mistakes before the time comes", :aggregate_failures do
    [["NoSuchJob"], [String], [CleanUpJob, :symbol]].each do |arguments|
      schedule = described_class.new
      schedule.add("0 3 * * * UTC", *arguments)

      expect { schedule.verify! }.to raise_error(Onelane::Error)
    end
    expect(broker.stats["pending"]).to eq(0)
  end

  it "refuses something that is not a cron expression" do
    expect { schedule.add("every now and then", CleanUpJob) }.to raise_error(Onelane::ConfigurationError)
  end
end
