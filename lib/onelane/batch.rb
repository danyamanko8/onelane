# frozen_string_literal: true

require "securerandom"

module Onelane
  # Collects the jobs enqueued in a block, to store them together with the job that comes after them.
  class Batch
    CURRENT = :onelane_batch
    private_constant :CURRENT

    # The batch whose block is running in this thread.
    def self.current = Thread.current[CURRENT]

    def initialize(on_success:)
      job, *args = on_success
      enqueuer = job.is_a?(Job::Enqueuer) ? job : job.set
      @on_success = enqueuer.request(args)
      @requests = []
    end

    def add(request)
      @requests << request
      true
    end

    # Returns the id of the job that runs last.
    def enqueue
      raise Error, "batches cannot be nested" if self.class.current

      Thread.current[CURRENT] = self
      begin
        yield
      ensure
        Thread.current[CURRENT] = nil
      end
      Onelane.broker.enqueue_batch(SecureRandom.uuid, @requests, on_success: @on_success)
      @on_success.id
    end
  end
end
