# frozen_string_literal: true

require "json"
require "time"

module Onelane
  # A snapshot of a job as Redis stored it. Changing a job always goes through the Broker.
  Record = Data.define(
    :id, :job_class, :args, :queue, :lanes, :status, :attempts, :max_attempts,
    :created_at, :run_at, :started_at, :finished_at, :error, :worker, :token
  ) do
    def self.from_redis(fields)
      time = ->(name) { fields[name] && Time.at(Rational(fields[name])).utc }

      new(
        id: fields.fetch("id"), job_class: fields.fetch("job_class"),
        args: JSON.parse(fields.fetch("args")), queue: fields.fetch("queue"), lanes: JSON.parse(fields.fetch("lanes")),
        status: fields.fetch("status"),
        attempts: Integer(fields.fetch("attempts")), max_attempts: Integer(fields.fetch("max_attempts")),
        created_at: time["created_at"], run_at: time["run_at"],
        started_at: time["started_at"], finished_at: time["finished_at"],
        error: fields["error"], worker: fields["worker"], token: fields["token"]
      )
    end

    # Active Job runs inside a wrapper, and its own class is what a reader wants to see.
    def name
      wrapped = args.first if job_class == "Onelane::ActiveJobWrapper"
      wrapped ? wrapped.fetch("job_class") : job_class
    end

    # The token proves who holds the lease, so it never leaves the process.
    def as_json(*)
      to_h.except(:token).transform_values { |value| value.is_a?(Time) ? value.iso8601(3) : value }
    end

    def to_json(*) = as_json.to_json(*)
  end
end
