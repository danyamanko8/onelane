# frozen_string_literal: true

# How many empty jobs per second one worker process performs. Deletes the namespace "onelane-benchmark".
#
#   bundle exec ruby -Ilib benchmark/throughput.rb [jobs] [threads]
require "onelane"

JOBS = Integer(ARGV.fetch(0, 20_000))
THREADS = Integer(ARGV.fetch(1, 10))

class PlainJob
  include Onelane::Job

  def perform(_number); end
end

class LaneJob
  include Onelane::Job

  lane { |number| "account:#{number % 100}" }

  def perform(_number); end
end

# The worst case: a worker never looks through the jobs that wait for the lane.
class OneLaneJob
  include Onelane::Job

  lane { "everything" }

  def perform(_number); end
end

Onelane.configure do |config|
  config.namespace = "onelane-benchmark"
  config.concurrency = THREADS
  config.logger = Logger.new(nil)
end

def delete_namespace
  redis = RedisClient.new(url: Onelane.config.redis_url)
  redis.scan("MATCH", "{onelane-benchmark}*", "COUNT", 1000).each_slice(1000) { |keys| redis.call("UNLINK", *keys) }
end

def measure
  started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  yield
  (JOBS / (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at)).round
end

puts "#{RUBY_DESCRIPTION}\n#{JOBS} jobs, #{THREADS} threads\n\n"
puts "jobs per second".ljust(16) + "enqueued".rjust(10) + "performed".rjust(11)
[PlainJob, LaneJob, OneLaneJob].each do |job_class|
  delete_namespace
  enqueued = measure { JOBS.times { |number| job_class.perform_async(number) } }
  performed = measure do
    worker = Onelane.config.build_worker.start
    sleep 0.02 while Onelane.broker.stats["completed"] < JOBS
    worker.stop
  end
  puts job_class.name.ljust(16) + enqueued.to_s.rjust(10) + performed.to_s.rjust(11)
end
delete_namespace
