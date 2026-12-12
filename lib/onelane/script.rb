# frozen_string_literal: true

require "digest"

module Onelane
  # A Lua script with the shared helpers prepended, called by its digest.
  class Script
    DIRECTORY = File.join(__dir__, "lua")
    COMMON = File.read(File.join(DIRECTORY, "_common.lua")).freeze

    attr_reader :source
    attr_reader :digest

    def initialize(name)
      @source = "#{COMMON}\n#{File.read(File.join(DIRECTORY, "#{name}.lua"))}".freeze
      @digest = Digest::SHA1.hexdigest(@source).freeze
    end

    # With once, the script is not repeated when the connection breaks before its answer.
    def call(redis, keys, arguments, once: false)
      command = once ? :call_once : :call
      redis.public_send(command, "EVALSHA", digest, keys.size, *keys, *arguments)
    rescue RedisClient::CommandError => e
      raise unless e.message.start_with?("NOSCRIPT")

      redis.public_send(command, "EVAL", source, keys.size, *keys, *arguments)
    end
  end
end
