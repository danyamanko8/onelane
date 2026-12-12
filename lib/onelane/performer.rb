# frozen_string_literal: true

module Onelane
  # Finds the class of a job and runs it.
  class Performer
    # around wraps every job, for example in the reloader of Rails.
    def initialize(around: ->(&block) { block.call })
      @around = around
    end

    def call(record)
      @around.call { Job.find(record.job_class).new.perform(*record.args) }
    end
  end
end
