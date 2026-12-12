# frozen_string_literal: true

require "active_job"
require_relative "../onelane"

module Onelane
  # Runs a job of Active Job inside a job of Onelane.
  class ActiveJobWrapper
    include Job

    def perform(job_data) = ActiveJob::Base.execute(job_data)
  end
end

module ActiveJob
  module QueueAdapters
    # config.active_job.queue_adapter = :onelane
    #
    # Extend a job class with Onelane::Lanes to choose its lanes.
    class OnelaneAdapter < AbstractAdapter
      def enqueue(job) = push(job, delay: 0)

      def enqueue_at(job, timestamp) = push(job, delay: [timestamp - Time.now.to_f, 0].max)

      private

      # Active Job retries a job under the same job_id, so the number of executions makes the id
      # unique. When a job runs twice after a crash, both runs ask for the same retry and get one.
      def push(job, delay:)
        lanes = job.class.is_a?(Onelane::Lanes) ? job.class.lanes_for(job.arguments) : []
        id = "#{job.job_id}-#{job.executions}"
        Onelane::ActiveJobWrapper.set(id:, lanes:, delay:, queue: job.queue_name).perform_async(job.serialize)
        job.provider_job_id = id
      end
    end
  end
end
