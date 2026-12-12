# frozen_string_literal: true

require "logger"
require "stringio"
require "timeout"

# The specs use a real Redis, each example under a namespace of its own.
module QueueHelpers
  def namespace = @namespace ||= "test-#{SecureRandom.hex(6)}"

  def redis = @redis ||= RedisClient.config(url: TEST_REDIS_URL).new_pool(size: 20)

  def build_broker(**) = Onelane::Broker.new(redis, namespace:, **)

  def enqueue(broker, job_class = "TestJob", **)
    request = Onelane::Request.new(job_class:, **)
    broker.enqueue(request)
    request.id
  end

  def eventually(within: 5)
    Timeout.timeout(within) { sleep 0.01 until yield }
  end

  def log_output = @log_output ||= StringIO.new

  def log_events = log_output.string.lines.map { |line| JSON.parse(line).fetch("event") }

  def test_logger = @test_logger ||= Logger.new(log_output, formatter: Onelane::JsonLogFormatter.new)

  def clean_up_queue
    return unless @namespace || @redis

    redis.scan("MATCH", "{#{namespace}}:*").each { |key| redis.call("DEL", key) }
    redis.close
  end
end
