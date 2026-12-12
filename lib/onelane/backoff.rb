# frozen_string_literal: true

module Onelane
  # Exponential delay between attempts. Half of it is random, so jobs that failed together
  # do not all come back at the same moment.
  class Backoff
    def initialize(base: 2, max: 3600, random: Random)
      @base = base
      @max = max
      @random = random
    end

    def delay(attempt)
      ceiling = [@base * (2**(attempt - 1)), @max].min
      (ceiling / 2.0) + (@random.rand * ceiling / 2.0)
    end
  end
end
