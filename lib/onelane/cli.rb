# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../onelane"
require_relative "launcher"

module Onelane
  # The onelane command. Everything but work prints JSON, so it can be piped into jq.
  class CLI
    # The commands and how many arguments each of them takes.
    COMMANDS = { "work" => 0, "stats" => 0, "list" => 1, "show" => 1, "retry" => 1 }.freeze

    def initialize(out: $stdout, err: $stderr)
      @out = out
      @err = err
    end

    # Returns the exit code.
    def run(arguments)
      command, *arguments = parser.parse(arguments)
      return 0 if @finished
      return usage unless COMMANDS[command] == arguments.size

      load_application if @path
      send(command, *arguments)
      0
    rescue Error, OptionParser::ParseError, LoadError => e
      failure(e.message)
    rescue RedisClient::Error => e
      failure("cannot reach Redis: #{e.message}")
    end

    private

    def parser
      @parser ||= OptionParser.new do |options|
        options.banner = <<~TEXT
          Usage: onelane COMMAND [options]

              work             run a worker
              stats            number of jobs by status
              list STATUS      pending, scheduled, processing or dead
              show ID          one job
              retry ID         put a dead job back into the queue

        TEXT
        options.on("-r", "--require PATH", "file with the jobs, or the folder of a Rails app") { |path| @path = path }
        options.on("-c", "--concurrency N", Integer, "threads of the worker") { |number| @concurrency = number }
        options.on("-q", "--queues A,B", Array, "queues to serve, the most important first") { |names| @queues = names }
        options.on("-v", "--version") { finish(VERSION) }
        options.on("-h", "--help") { finish(options.to_s) }
      end
    end

    def load_application
      path = File.expand_path(@path)
      path = File.join(path, "config/environment.rb") if File.directory?(path)
      require path
      # This command loads the gem before the application, so the gem could not see Active Job yet.
      require_relative "active_job" if defined?(ActiveJob)
    end

    # The command line wins over Onelane.configure.
    def work
      config = Onelane.config
      config.concurrency = @concurrency if @concurrency
      config.queues = @queues if @queues
      Launcher.new(config.build_worker(performer:), shutdown_timeout: config.shutdown_timeout).run
    end

    # Rails reloads code and returns database connections around every job.
    def performer
      return Performer.new unless defined?(Rails.application)

      Performer.new(around: Rails.application.reloader.method(:wrap))
    end

    def stats = print_json(Onelane.broker.stats.merge("queues" => Onelane.broker.queues))

    def list(status)
      raise Error, "unknown status: #{status}" unless Broker::STATUSES.include?(status)

      print_json Onelane.broker.list(status).map(&:as_json)
    end

    def show(id) = print_json(find(id).as_json)

    def retry(id)
      find(id)
      raise Error, "only a dead job can be retried" unless Onelane.broker.retry(id)

      show(id)
    end

    def find(id) = Onelane.broker.find(id) || raise(Error, "job not found: #{id}")

    def print_json(value) = @out.puts(JSON.pretty_generate(value))

    def finish(text)
      @out.puts text
      @finished = true
    end

    def failure(message)
      @err.puts "Error: #{message}"
      1
    end

    def usage
      @err.puts parser
      2
    end
  end
end
