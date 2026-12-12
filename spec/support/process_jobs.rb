# frozen_string_literal: true

# Loaded by the worker processes that the integration specs start.
RESULTS = RedisClient.config(url: ENV.fetch("REDIS_URL")).new_pool(size: 10)

Onelane.configure do |config|
  config.namespace = ENV.fetch("NAMESPACE")
  config.lease = 1
  config.poll_interval = 0.05
end

# Loaded after the gem, as in a worker of a Rails app.
if ENV["ACTIVE_JOB"]
  require "active_job"

  # Writes down that it was performed.
  class RecordActiveJob < ActiveJob::Base
    def perform(name) = RecordJob.new.perform(name)
  end
end

# Writes down when it starts and finishes.
class RecordJob
  include Onelane::Job

  def perform(name, seconds = 0)
    key = "{#{ENV.fetch('NAMESPACE')}}:results"
    RESULTS.call("RPUSH", key, "started:#{name}")
    sleep seconds
    RESULTS.call("RPUSH", key, "finished:#{name}")
  end
end
