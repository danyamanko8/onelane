# frozen_string_literal: true

require "json"
require "time"

module Onelane
  # One JSON object per line.
  class JsonLogFormatter
    def call(severity, time, _program, message)
      details = message.is_a?(Hash) ? message : { message: message.to_s }
      "#{JSON.generate({ time: time.utc.iso8601(3), level: severity.downcase, **details })}\n"
    end
  end
end
