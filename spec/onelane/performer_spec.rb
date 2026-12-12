# frozen_string_literal: true

RSpec.describe Onelane::Performer do
  def record(job_class, *args) = instance_double(Onelane::Record, job_class:, args:)

  it "runs the job with its arguments, inside the block it was given", :aggregate_failures do
    stub_const("SumJob", Class.new do
      include Onelane::Job

      def perform(*numbers) = numbers.sum
    end)
    wrapped = false
    around = lambda do |&block|
      wrapped = true
      block.call
    end

    expect(described_class.new(around:).call(record("SumJob", 1, 2))).to eq(3)
    expect(wrapped).to be(true)
  end

  it "refuses classes that are not jobs", :aggregate_failures do
    %w[Kernel File NoSuchJob not-a-constant].each do |name|
      expect { described_class.new.call(record(name)) }.to raise_error(Onelane::UnknownJobClass, /#{name}/)
    end
  end

  it "lets a NameError of the job through" do
    stub_const("TypoJob", Class.new do
      include Onelane::Job

      def perform = undefined_thing
    end)

    expect { described_class.new.call(record("TypoJob")) }.to raise_error(NameError, /undefined_thing/)
  end
end
