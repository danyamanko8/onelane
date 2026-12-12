# frozen_string_literal: true

require "digest"
require "fugit"

module Onelane
  # Enqueues jobs at the times of a cron expression. Every worker does it, and the time is a part of
  # the id of the job, so only the first one succeeds and no leader is needed.
  class Schedule
    Entry = Data.define(:cron, :job_class, :args) do
      # The class is found by name every time, because Rails replaces classes when it reloads code.
      def request(time)
        id = Digest::SHA256.hexdigest(["cron", job_class, *args, cron.original, time].join(":"))
        Job.find(job_class).set(id:).request(args)
      end
    end

    def initialize
      @entries = []
    end

    # Takes the class or its name.
    def add(expression, job_class, *args)
      cron = Fugit.parse_cron(expression)
      raise ConfigurationError, "not a cron expression: #{expression.inspect}" unless cron

      @entries << Entry.new(cron:, job_class: job_class.to_s, args:)
    end

    def empty? = @entries.empty?

    # Raises for a job that could not be enqueued, so a mistake shows when the worker starts
    # and not at three in the morning.
    def verify! = @entries.each { |entry| entry.request(0) }

    # Enqueues the jobs whose time came after one moment and not later than the other.
    # A job whose time has passed several times since then runs once.
    def enqueue_due(after:, until_time:)
      @entries.filter_map do |entry|
        time = entry.cron.previous_time(Time.at(until_time.to_i + 1)).to_i
        next if time <= after.to_i

        request = entry.request(time)
        request.id if Onelane.enqueue(request)
      end
    end
  end
end
