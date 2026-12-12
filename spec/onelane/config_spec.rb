# frozen_string_literal: true

RSpec.describe Onelane::Config do
  subject(:config) { described_class.new }

  it "has defaults" do
    expect(config).to have_attributes(concurrency: 5, lease: 30, queues: ["default"], namespace: "onelane")
  end

  it "refuses values that make no sense", :aggregate_failures do
    {
      lease: 0, keep_completed: 0, queues: [], poll_interval: "1", shutdown_timeout: -1, concurrency: 1.5
    }.each do |name, value|
      expect { config.public_send(:"#{name}=", value) }.to raise_error(Onelane::ConfigurationError, /#{name[..4]}/)
    end
  end

  it "takes symbols for the names of queues" do
    config.queues = %i[critical default]

    expect(config.queues).to eq(%w[critical default])
  end

  it "builds no worker with a mistake in the schedule" do
    config.cron "0 3 * * *", "NoSuchJob"

    expect { config.build_worker }.to raise_error(Onelane::UnknownJobClass, /NoSuchJob/)
  end
end
