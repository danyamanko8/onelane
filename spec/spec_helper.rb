# frozen_string_literal: true

if ENV["COVERAGE"]
  require "simplecov"
  SimpleCov.start do
    skip "/spec/"
    enable_coverage :branch
  end
end

TEST_REDIS_URL = ENV.fetch("TEST_REDIS_URL", "redis://localhost:6379/15")

require "onelane"
require_relative "support/queue_helpers"

RSpec::Matchers.define_negated_matcher :not_include, :include

RSpec.configure do |config|
  config.mock_with(:rspec) { |mocks| mocks.verify_partial_doubles = true }
  config.disable_monkey_patching!
  config.filter_run_when_matching :focus
  config.example_status_persistence_file_path = "tmp/rspec_status.txt"

  config.include QueueHelpers
  config.after do
    Onelane.broker = nil
    clean_up_queue
  end
end
