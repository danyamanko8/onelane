# frozen_string_literal: true

# Background jobs on Redis. Jobs in the same lane run one at a time, different lanes run in parallel.
module Onelane
  class Error < StandardError
  end

  class ConfigurationError < Error
  end

  class InvalidJob < Error
  end

  class UnknownJobClass < Error
  end

  LOCK = Mutex.new
  private_constant :LOCK

  class << self
    def config = @config ||= Config.new

    # Call it while the application boots, before the first job is enqueued.
    def configure = yield(config)

    def broker = LOCK.synchronize { @broker ||= config.build_broker }

    attr_writer :broker

    # Returns false when the job is a duplicate. Inside a batch the jobs are stored at its end.
    def enqueue(request) = Batch.current ? Batch.current.add(request) : broker.enqueue(request)

    # Enqueues the jobs of the block together, and one more when all of them have completed:
    #
    #   Onelane.batch(on_success: [SendReportJob, 42]) { rows.each { |row| ImportRowJob.perform_async(row) } }
    def batch(on_success:, &) = Batch.new(on_success:).enqueue(&)
  end
end

require_relative "onelane/version"
require_relative "onelane/backoff"
require_relative "onelane/lanes"
require_relative "onelane/job"
require_relative "onelane/batch"
require_relative "onelane/json_log_formatter"
require_relative "onelane/performer"
require_relative "onelane/record"
require_relative "onelane/request"
require_relative "onelane/schedule"
require_relative "onelane/script"
require_relative "onelane/broker"
require_relative "onelane/config"
require_relative "onelane/worker"
require_relative "onelane/active_job" if defined?(ActiveJob)
