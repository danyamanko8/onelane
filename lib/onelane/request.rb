# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"

module Onelane
  # Checks a new job before it reaches Redis.
  class Request
    MAX_LANES = 20
    MAX_NAME_LENGTH = 200
    MAX_ARGS_BYTES = 64 * 1024
    DEFAULT_MAX_ATTEMPTS = 10

    attr_reader :id
    attr_reader :delay

    def initialize(job_class:, args: [], id: SecureRandom.uuid, queue: "default", lanes: [], delay: 0,
                   max_attempts: DEFAULT_MAX_ATTEMPTS, unique_for: nil, expires_in: nil, rate_limit: nil)
      @id = name!("id", id)
      @job_class = name!("the class of a job", job_class)
      @args = args!(args)
      @queue = name!("queue", queue)
      @lanes = lanes!(lanes)
      @delay = seconds!("delay", delay, minimum: 0)
      @max_attempts = count!("max_attempts", max_attempts)
      @unique_for = unique_for && seconds!("unique_for", unique_for)
      @expires_in = expires_in && seconds!("expires_in", expires_in)
      @rate_limit = rate_limit && rate_limit!(**rate_limit)
    end

    # Names and values in one flat list, as Redis takes them.
    def fields
      fields = {
        "id" => id, "job_class" => @job_class, "args" => @args, "queue" => @queue,
        "lanes" => JSON.generate(@lanes), "max_attempts" => @max_attempts
      }
      fields.update("unique_for" => @unique_for, "unique_key" => unique_key) if @unique_for
      fields["expires_in"] = @expires_in if @expires_in
      fields.update(@rate_limit) if @rate_limit
      fields.flat_map { |name, value| [name, value.to_s] }
    end

    private

    def unique_key = "unique:#{Digest::SHA256.hexdigest("#{@job_class}:#{@args}")}"

    def name!(field, value)
      value = value.name if value.is_a?(Symbol)
      return value.dup.freeze if value.is_a?(String) && !value.strip.empty? && value.length <= MAX_NAME_LENGTH

      raise InvalidJob, "#{field} must be a non-empty string of at most #{MAX_NAME_LENGTH} characters"
    end

    def lanes!(value)
      raise InvalidJob, "lanes must be an array" unless value.is_a?(Array)

      lanes = value.map { |lane| name!("a lane", lane) }.uniq
      raise InvalidJob, "a job can be in at most #{MAX_LANES} lanes" if lanes.size > MAX_LANES

      lanes
    end

    # A symbol or a Time would silently come back from Redis as a string.
    def args!(value)
      json = JSON.generate(value)
      raise InvalidJob, "arguments are larger than #{MAX_ARGS_BYTES} bytes" if json.bytesize > MAX_ARGS_BYTES
      return json if JSON.parse(json) == value

      raise InvalidJob, "arguments must be strings, numbers, booleans, nil, arrays or hashes with string keys"
    rescue JSON::JSONError => e
      raise InvalidJob, "arguments cannot be stored as JSON: #{e.message}"
    end

    def count!(field, value)
      return value if value.is_a?(Integer) && value.positive?

      raise InvalidJob, "#{field} must be a positive integer"
    end

    # Accepts durations of Active Support too.
    def seconds!(field, value, minimum: Float::MIN)
      raise TypeError if value.is_a?(String)

      seconds = Float(value)
      return seconds if seconds.finite? && seconds >= minimum

      raise InvalidJob, "#{field} must be #{minimum.zero? ? 'zero or more' : 'more than zero'} seconds"
    rescue TypeError
      raise InvalidJob, "#{field} must be a number of seconds"
    end

    def rate_limit!(name:, limit:, per:)
      { "limiter" => name!("the name of a rate limit", name), "limit" => count!("limit", limit),
        "limit_period" => seconds!("per", per) }
    end
  end
end
