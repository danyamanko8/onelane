# frozen_string_literal: true

require "json"
require "redis_client"
require "securerandom"

module Onelane
  # The only class that talks to Redis. Every change of a job's state is one Lua script,
  # so no other client can see or cause a half-finished change.
  class Broker
    KEYS = %w[pending scheduled processing dead lanes counters queues limiters].freeze
    STATUSES = %w[pending scheduled processing dead].freeze
    TOTALS = %w[completed failed expired].freeze
    SCRIPTS = %i[enqueue open_batch close_batch claim extend complete fail release reap retry]
              .to_h { |name| [name, Script.new(name)] }.freeze

    MAX_ERROR_LENGTH = 1_000

    # Seconds to wait before the first and the second repetition of a command.
    RECONNECT_DELAYS = [0, 0.5].freeze

    attr_reader :lease

    # Servers and load balancers close idle connections, for example while a long job runs, so a
    # command is repeated on a new one. That is safe, because a job can be stored and settled only
    # once. The two exceptions, #claim and #enqueue_batch, are never repeated.
    def self.connect(url:, pool_size: 5, **)
      new(RedisClient.config(url:, reconnect_attempts: RECONNECT_DELAYS).new_pool(size: pool_size, timeout: 5), **)
    end

    # keep_completed and keep_dead are the seconds after which a finished job is deleted.
    def initialize(redis, namespace: "onelane", lease: 30, keep_completed: 24 * 60 * 60, keep_dead: 30 * 24 * 60 * 60)
      @redis = redis
      @lease = lease
      @keep_completed = keep_completed.ceil
      @keep_dead = keep_dead.ceil
      @root = "{#{namespace}}:"
      @keys = KEYS.map { |name| key(name) }
    end

    # Returns false when the job is a duplicate, so a client can safely repeat a request.
    def enqueue(request) = run(:enqueue, request.delay, *request.fields) == 1

    # All jobs or none are stored. on_success is enqueued when every job has completed.
    def enqueue_batch(batch, requests, on_success:)
      calls = [
        [:open_batch, batch, @keep_dead, on_success.delay, JSON.generate(on_success.fields)],
        *requests.map { |request| [:enqueue, request.delay, *request.fields, "batch", batch] },
        [:close_batch, batch]
      ]
      # A transaction cannot load a missing script, so they are loaded before it.
      calls.map(&:first).uniq.each { |name| @redis.call("SCRIPT", "LOAD", SCRIPTS.fetch(name).source) }

      @redis.multi do |transaction|
        calls.each do |name, *arguments|
          transaction.call_once("EVALSHA", SCRIPTS.fetch(name).digest, @keys.size, *@keys, @root, *arguments)
        end
      end
    end

    # A repeated claim would take a second job and leave the first one waiting for its lease to end.
    def claim(worker:, queues: ["default"])
      fields = run(:claim, SecureRandom.hex(16), worker, lease, @keep_completed, *queues, once: true)
      Record.from_redis(fields.each_slice(2).to_h) if fields
    end

    # Returns the ids of the jobs that other workers have taken over.
    def extend_leases(jobs)
      return [] if jobs.empty?

      run(:extend, lease, *jobs.flat_map { |job| [job.id, job.token] })
    end

    def complete(job) = run(:complete, job.id, job.token, @keep_completed) == 1

    def fail(job, error:, retry_in:)
      run(:fail, job.id, job.token, error[0, MAX_ERROR_LENGTH], retry_in, @keep_dead)
    end

    def release(job) = run(:release, job.id, job.token) == 1

    def reap = run(:reap, @keep_dead)

    def retry(id) = run(:retry, id) == 1

    def find(id)
      fields = @redis.call("HGETALL", key("job:#{id}"))
      Record.from_redis(fields) unless fields.empty?
    end

    # The next jobs first, and of the dead ones the latest.
    def list(status, limit: 50)
      raise ArgumentError, "unknown status: #{status}" unless STATUSES.include?(status)

      order = status == "dead" ? ["REV"] : []
      ids = @redis.call("ZRANGE", key(status), 0, limit - 1, *order)
      jobs = @redis.pipelined { |pipeline| ids.each { |id| pipeline.call("HGETALL", key("job:#{id}")) } }
      jobs.reject(&:empty?).map { |fields| Record.from_redis(fields) }
    end

    def stats
      *counts, totals = @redis.pipelined do |pipeline|
        STATUSES.each { |status| pipeline.call("ZCARD", key(status)) }
        pipeline.call("HMGET", key("counters"), *TOTALS)
      end
      STATUSES.zip(counts).to_h.merge(TOTALS.zip(totals.map(&:to_i)).to_h)
    end

    def busy_lanes = @redis.call("HKEYS", key("lanes")).sort

    # Jobs that could start now by queue, and how many seconds the first one has been ready:
    # the first sign of too few workers.
    def queues
      seconds, microseconds = @redis.call("TIME").map(&:to_i)
      now = seconds + (microseconds / 1_000_000.0)

      @redis.call("SMEMBERS", key("queues")).sort.to_h do |queue|
        first = @redis.call("ZRANGE", key("ready:#{queue}"), 0, 0).first
        ready_at = first && @redis.call("HGET", key("job:#{first}"), "ready_at")
        wait = ready_at ? [now - ready_at.to_f, 0.0].max : 0.0
        [queue, { "ready" => @redis.call("ZCARD", key("ready:#{queue}")), "wait" => wait.round(3) }]
      end
    end

    private

    def run(name, *arguments, once: false) = SCRIPTS.fetch(name).call(@redis, @keys, [@root, *arguments], once:)

    def key(name) = "#{@root}#{name}"
  end
end
