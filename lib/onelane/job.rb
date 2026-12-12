# frozen_string_literal: true

module Onelane
  # Makes a class a background job:
  #
  #   class SyncAccountJob
  #     include Onelane::Job
  #     lane { |account_id| "account:#{account_id}" }
  #
  #     def perform(account_id) = Account.find(account_id).sync
  #   end
  #
  #   SyncAccountJob.perform_async(42)
  module Job
    def self.included(job_class)
      job_class.extend(Lanes, Options, ClassMethods)
    end

    # The class with this name. Names come from Redis, so only job classes are accepted.
    def self.find(name)
      found = Object.const_get(name)
      return found if found.is_a?(Class) && found.include?(Job)

      raise UnknownJobClass, "#{name} does not include Onelane::Job"
    rescue NameError => e
      raise UnknownJobClass, "cannot load #{name}, is its file required by the worker? #{e.message}"
    end

    # Options of a class. A subclass inherits them.
    module Options
      def queue(name) = job_options[:queue] = name

      def max_attempts(number) = job_options[:max_attempts] = number

      # A second job with the same arguments is ignored until the first one has finished,
      # and for this many seconds at most.
      def unique_for(seconds) = job_options[:unique_for] = seconds

      # A job that could not start in time is dropped.
      def expires_in(seconds) = job_options[:expires_in] = seconds

      # At most limit jobs start in any period of so many seconds. With a block, the limit is
      # counted separately for each value it returns.
      def rate_limit(limit, per:, &key) = job_options[:rate_limit] = { limit:, per:, key: }

      def job_options
        @job_options ||= superclass.respond_to?(:job_options) ? superclass.job_options.dup : {}
      end
    end

    # Ways to enqueue a job.
    module ClassMethods
      # Returns the id of the job, or nil when it is a duplicate.
      def perform_async(*) = set.perform_async(*)

      def perform_in(seconds, *) = set(delay: seconds).perform_async(*)

      def perform_at(time, *) = perform_in([time.to_f - Time.now.to_f, 0].max, *)

      # Options for one job: id, queue, lanes, delay, max_attempts, unique_for, expires_in.
      def set(**options) = Enqueuer.new(self, options)
    end

    # A class together with the options given to #set.
    class Enqueuer
      def initialize(job_class, options)
        @job_class = job_class
        @options = options
      end

      def perform_async(*args)
        request = request(args)
        request.id if Onelane.enqueue(request)
      end

      def request(args)
        options = { lanes: @job_class.lanes_for(args), **@job_class.job_options, **@options }
        options[:rate_limit] = rate_limit(args, **options[:rate_limit]) if options[:rate_limit]
        Request.new(job_class: @job_class.name, args:, **options)
      end

      private

      def rate_limit(args, limit:, per:, key:)
        { name: [@job_class.name, key&.call(*args)].compact.join(":"), limit:, per: }
      end
    end
  end
end
