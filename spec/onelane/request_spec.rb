# frozen_string_literal: true

RSpec.describe Onelane::Request do
  def fields(**) = described_class.new(job_class: "SendMail", **).fields.each_slice(2).to_h

  it "fills in the defaults" do
    expect(fields).to match(
      "id" => /\A\h{8}-/, "job_class" => "SendMail", "args" => "[]", "queue" => "default", "lanes" => "[]",
      "max_attempts" => "10"
    )
  end

  it "takes a symbol for the name of a queue" do
    expect(fields(queue: :low)["queue"]).to eq("low")
  end

  it "removes repeated lanes" do
    expect(fields(lanes: %w[a b a])["lanes"]).to eq('["a","b"]')
  end

  it "gives jobs with the same arguments the same unique key", :aggregate_failures do
    keys = [[1], [1], [2]].map { |args| fields(args:, unique_for: 60)["unique_key"] }

    expect(keys[0]).to eq(keys[1])
    expect(keys[0]).not_to eq(keys[2])
  end

  {
    "a blank class" => { job_class: " " },
    "an anonymous class" => { job_class: nil },
    "a blank id" => { id: "" },
    "a number for a queue" => { queue: 1 },
    "lanes that are not an array" => { lanes: "a" },
    "a blank lane" => { lanes: [""] },
    "too many lanes" => { lanes: ("a".."z").to_a },
    "a symbol in the arguments" => { args: [:a] },
    "a hash with symbol keys" => { args: [{ a: 1 }] },
    "a time in the arguments" => { args: [Time.now] },
    "a number JSON does not have" => { args: [Float::NAN] },
    "arguments that are nested too deeply" => { args: 200.times.reduce([]) { |inner, _| [inner] } },
    "arguments that are too large" => { args: ["x" * 70_000] },
    "no attempts" => { max_attempts: 0 },
    "a negative delay" => { delay: -1 },
    "an endless delay" => { delay: Float::INFINITY },
    "a delay that is not a number" => { delay: "5" },
    "no time to expire" => { expires_in: 0 },
    "a rate limit of zero" => { rate_limit: { name: "a", limit: 0, per: 1 } }
  }.each do |description, options|
    it "rejects #{description}" do
      expect { described_class.new(job_class: "SendMail", **options) }.to raise_error(Onelane::InvalidJob)
    end
  end
end
