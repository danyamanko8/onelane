# frozen_string_literal: true

module Onelane
  # Lets a job class choose its lanes from the arguments of the job:
  #
  #   lane { |account_id| "account:#{account_id}" }
  #
  # A block may return several lanes, and nil for none.
  module Lanes
    def lane(&block)
      @lane_block = block
    end

    def lanes_for(args)
      block = lane_block
      block ? Array(block.call(*args)).map(&:to_s) : []
    end

    protected

    def lane_block
      @lane_block || (superclass.lane_block if superclass.is_a?(Lanes))
    end
  end
end
