# frozen_string_literal: true

# ruby -Ilib examples/enqueue.rb
require_relative "jobs"

40.times { SyncAccountJob.perform_async(rand(1..5)) }
20.times { |number| SendReportJob.perform_async("reader#{number}@example.com") }
10.times { UnstableJob.perform_async }
5.times { |number| SendReportJob.perform_in(60 * (number + 1), "later#{number}@example.com") }
