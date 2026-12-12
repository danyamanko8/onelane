# frozen_string_literal: true

require "onelane/cli"
require "tempfile"

RSpec.describe Onelane::CLI do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:broker) { build_broker }

  before { Onelane.broker = broker }

  def run(*arguments) = described_class.new(out:, err:).run(arguments)

  def json = JSON.parse(out.string)

  it "shows the statistics", :aggregate_failures do
    enqueue(broker)

    expect(run("stats")).to eq(0)
    expect(json).to include("pending" => 1, "queues" => { "default" => include("ready" => 1) })
  end

  it "lists and shows jobs", :aggregate_failures do
    id = enqueue(broker)

    expect(run("list", "pending")).to eq(0)
    expect(json.map { |job| job["id"] }).to eq([id])
    out.reopen(+"")
    expect(run("show", id)).to eq(0)
    expect(json).to include("id" => id).and(not_include("token"))
  end

  it "retries a dead job", :aggregate_failures do
    id = enqueue(broker, max_attempts: 1)
    broker.fail(broker.claim(worker: "w1"), error: "boom", retry_in: 0)

    expect(run("retry", id)).to eq(0)
    expect(json["status"]).to eq("pending")
  end

  it "explains a mistake and returns 1", :aggregate_failures do
    [%w[show unknown], %w[retry unknown], %w[list lost], %w[stats --wrong], %w[stats -r ./no_such_file]].each do |line|
      err.reopen(+"")
      expect(run(*line)).to eq(1)
      expect(err.string).to start_with("Error: ")
    end
  end

  it "shows the usage for a wrong command and returns 2", :aggregate_failures do
    [[], %w[dance], %w[show], %w[stats extra]].each do |line|
      err.reopen(+"")
      expect(run(*line)).to eq(2)
      expect(err.string).to include("Usage: onelane")
    end
  end

  it "does not hide an error of the application" do
    Tempfile.create(["application", ".rb"]) do |file|
      file.write('raise ArgumentError, "the real reason"')
      file.close

      expect { run("stats", "-r", file.path) }.to raise_error(ArgumentError, "the real reason")
    end
  end

  it "shows its version" do
    run("--version")

    expect(out.string).to eq("#{Onelane::VERSION}\n")
  end
end
