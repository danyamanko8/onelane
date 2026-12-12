# frozen_string_literal: true

require "onelane"

# The syncs of one account run one by one, different accounts run in parallel.
class SyncAccountJob
  include Onelane::Job

  lane { |account_id| "account:#{account_id}" }

  def perform(_account_id) = sleep(rand(0.5..2.0))
end

# A job without a lane.
class SendReportJob
  include Onelane::Job

  def perform(_email) = sleep(rand(0.2..1.0))
end

# Fails half of the time, to watch the retries.
class UnstableJob
  include Onelane::Job

  max_attempts 3

  def perform = rand < 0.5 && raise("the other side did not answer")
end
