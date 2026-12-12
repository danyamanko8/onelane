# frozen_string_literal: true

module Onelane
  # Runs jobs on a fixed number of threads. One more thread renews the leases of running jobs
  # and takes back the jobs of workers that died.
  class Worker
    # SystemExit too: a job that calls exit has failed, and must not stop the others.
    ERRORS = [StandardError, ScriptError, SystemStackError, SystemExit].freeze

    def initialize(broker:, logger:, name:, concurrency: 5, queues: ["default"], poll_interval: 1.0,
                   schedule: Schedule.new, backoff: Backoff.new, performer: Performer.new)
      @broker = broker
      @logger = logger
      @name = name
      @concurrency = concurrency
      @queues = queues
      @poll_interval = poll_interval
      @schedule = schedule
      @backoff = backoff
      @performer = performer
      @running = {}
      @lock = Mutex.new
      @wake_up = ConditionVariable.new
      @state = :new
      @threads = []
    end

    def start
      @lock.synchronize do
        raise "worker has already been started" unless @state == :new

        @state = :working
      end
      log(:info, "worker.started", concurrency: @concurrency, queues: @queues)
      @maintenance = spawn_thread { maintain }
      @clock = spawn_thread { follow_schedule } unless @schedule.empty?
      @threads = Array.new(@concurrency) { spawn_thread { process_jobs } }
      self
    end

    # Finishes the running jobs but takes no new ones until #resume.
    def pause = change_state(from: :working, to: :paused)

    def resume = change_state(from: :paused, to: :working)

    # Waits for the running jobs. What is still running after the timeout goes back to the queue.
    def stop(timeout: 25)
      switch_to(:stopping)
      deadline = monotonic_time + timeout
      @clock&.join
      @threads.each { |thread| thread.join([deadline - monotonic_time, 0].max) }
      @threads.each(&:kill).each(&:join)
      hand_back_running_jobs
      switch_to(:stopped)
      @maintenance&.join
      log(:info, "worker.stopped")
    end

    private

    def process_jobs
      until state == :stopping
        job = claim if state == :working
        job ? process(job) : wait(@poll_interval * rand(0.75..1.25))
      end
    end

    def claim
      @broker.claim(worker: @name, queues: @queues)
    rescue RedisClient::Error => e
      log(:error, "redis.unavailable", error: describe(e))
      nil
    end

    # Not an ensure block: a thread killed by #stop has to leave its job in @running.
    def process(job)
      @lock.synchronize { @running[job.id] = job }
      settle(job, perform(job))
      @lock.synchronize { @running.delete(job.id) }
    end

    def perform(job)
      started_at = monotonic_time
      @performer.call(job)
      log(:info, "job.performed", job:, duration: (monotonic_time - started_at).round(3))
      nil
    rescue *ERRORS => e
      log(:warn, "job.failed", job:, duration: (monotonic_time - started_at).round(3), error: describe(e))
      e
    end

    # When Redis is down here, the lease runs out and the job is performed again.
    def settle(job, error)
      status =
        if error
          @broker.fail(job, error: describe(error), retry_in: @backoff.delay(job.attempts))
        elsif @broker.complete(job)
          "completed"
        end
      status ? log(:info, "job.#{status}", job:) : log(:warn, "job.lease_lost", job:)
    rescue RedisClient::Error => e
      log(:error, "job.not_settled", job:, error: describe(e))
    end

    def hand_back_running_jobs
      running_jobs.each do |job|
        log(:warn, "job.handed_back", job:) if @broker.release(job)
      rescue RedisClient::Error => e
        log(:error, "job.not_handed_back", job:, error: describe(e))
      end
    end

    # Three chances to renew a lease before it runs out. Goes on while the worker is stopping,
    # because the running jobs still need their leases.
    def maintain
      until state == :stopped
        renew_and_reap
        wait(@broker.lease / 3.0, unless_state: :stopped)
      end
    end

    def renew_and_reap
      @broker.extend_leases(running_jobs).each { |id| log(:warn, "job.lease_lost", job_id: id) }
      @broker.reap.each { |id| log(:warn, "job.recovered", job_id: id) }
    rescue RedisClient::Error => e
      log(:error, "redis.unavailable", error: describe(e))
    end

    # The moment moves on only after a success, so a job is not missed while Redis is down.
    def follow_schedule
      checked_at = Time.now
      until state == :stopping
        begin
          now = Time.now
          @schedule.enqueue_due(after: checked_at, until_time: now)
                   .each { |id| log(:info, "schedule.enqueued", job_id: id) }
          checked_at = now
        rescue RedisClient::Error => e
          log(:error, "redis.unavailable", error: describe(e))
        end
        wait(1)
      end
    end

    # An unexpected error is a bug in the worker itself: better to crash and be restarted
    # than to keep running with fewer threads.
    def spawn_thread(&)
      Thread.new(&).tap { |thread| thread.abort_on_exception = true }
    end

    def running_jobs = @lock.synchronize { @running.values }

    def state = @lock.synchronize { @state }

    def change_state(from:, to:)
      @lock.synchronize do
        return false unless @state == from

        @state = to
        @wake_up.broadcast
      end
      log(:info, "worker.#{to}")
      true
    end

    def switch_to(state)
      @lock.synchronize do
        @state = state
        @wake_up.broadcast
      end
    end

    def wait(seconds, unless_state: :stopping)
      @lock.synchronize { @wake_up.wait(@lock, seconds) unless @state == unless_state }
    end

    # A message can contain any bytes, and it has to reach the log, Redis and the dashboard.
    def describe(error) = "#{error.class}: #{error.message.dup.force_encoding(Encoding::UTF_8).scrub}"

    def monotonic_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def log(level, event, job: nil, **details)
      details = { job_id: job.id, job_class: job.name, attempt: job.attempts, **details } if job
      @logger.public_send(level, { event:, worker: @name, **details })
    end
  end
end
