# frozen_string_literal: true

require "logger"
require "socket"

module Onelane
  # Settings of this process, set with Onelane.configure.
  class Config
    # Where jobs are kept. Every process of an application needs the same two values.
    attr_accessor :redis_url, :namespace

    # Seconds after which the job of a silent worker goes to another one.
    attr_reader :lease

    # Threads of a worker.
    attr_reader :concurrency

    # The queues it serves, the most important first.
    attr_reader :queues

    # Seconds between two looks at an empty queue, and seconds for running jobs to finish on exit.
    attr_reader :poll_interval, :shutdown_timeout

    # Seconds after which a completed and a dead job are deleted. An id can be used again after that.
    attr_reader :keep_completed, :keep_dead

    attr_accessor :worker_name
    attr_accessor :logger

    attr_reader :schedule

    def initialize
      @redis_url = ENV.fetch("REDIS_URL", "redis://localhost:6379/0")
      @namespace = "onelane"
      @lease = 30
      @concurrency = 5
      @queues = ["default"]
      @poll_interval = 1
      @shutdown_timeout = 25
      @keep_completed = 24 * 60 * 60
      @keep_dead = 30 * 24 * 60 * 60
      @worker_name = "#{Socket.gethostname}:#{Process.pid}"
      @logger = Logger.new($stdout, level: :info, formatter: JsonLogFormatter.new)
      @schedule = Schedule.new
    end

    %i[lease poll_interval shutdown_timeout keep_completed keep_dead].each do |name|
      define_method(:"#{name}=") do |value|
        unless value.is_a?(Numeric) && value.positive?
          raise ConfigurationError, "#{name} must be a positive number of seconds"
        end

        instance_variable_set(:"@#{name}", value)
      end
    end

    def concurrency=(value)
      raise ConfigurationError, "concurrency must be a positive integer" unless value.is_a?(Integer) && value.positive?

      @concurrency = value
    end

    def queues=(names)
      raise ConfigurationError, "a worker needs at least one queue" if names.empty?

      @queues = names.map(&:to_s)
    end

    # config.cron "0 3 * * * Europe/Kyiv", CleanUpJob
    def cron(expression, job_class, *) = schedule.add(expression, job_class, *)

    # One connection for every thread of a worker and one for each of its two service threads.
    def build_broker
      Broker.connect(url: redis_url, namespace:, lease:, keep_completed:, keep_dead:, pool_size: concurrency + 2)
    end

    def build_worker(performer: Performer.new)
      schedule.verify!
      Worker.new(broker: Onelane.broker, logger:, name: worker_name, concurrency:, queues:, poll_interval:,
                 schedule:, performer:)
    end
  end
end
