# frozen_string_literal: true

module Onelane
  # Turns Unix signals into calls on the worker.
  class Launcher
    SIGNALS = %w[TERM INT TSTP USR2].freeze

    def initialize(worker, shutdown_timeout:)
      @worker = worker
      @shutdown_timeout = shutdown_timeout
      @signals = Thread::Queue.new
    end

    # A trap handler cannot take a lock, so it only passes the signal on to this thread.
    def run
      SIGNALS.each { |signal| trap(signal) { @signals << signal } }
      @worker.start

      loop do
        case @signals.pop
        when "TSTP" then @worker.pause
        when "USR2" then @worker.resume
        else break
        end
      end
      @worker.stop(timeout: @shutdown_timeout)
    end
  end
end
