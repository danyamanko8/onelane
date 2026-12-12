# frozen_string_literal: true

RSpec.describe Onelane::Backoff do
  def delays(random_value)
    backoff = described_class.new(base: 2, max: 60, random: instance_double(Random, rand: random_value))
    [1, 2, 3, 10].map { |attempt| backoff.delay(attempt) }
  end

  it "doubles the delay up to the limit" do
    expect(delays(1.0)).to eq([2.0, 4.0, 8.0, 60.0])
  end

  it "takes at least half of it" do
    expect(delays(0.0)).to eq([1.0, 2.0, 4.0, 30.0])
  end
end
