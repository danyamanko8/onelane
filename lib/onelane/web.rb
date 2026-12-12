# frozen_string_literal: true

require "erb"
require "rack"
require "uri"
require_relative "../onelane"
require_relative "metrics"

module Onelane
  # The dashboard, a Rack application. In config/routes.rb: mount Onelane::Web, at: "/onelane"
  #
  # It has no sign-in of its own, so mount it behind the one of your application.
  class Web
    LIMIT = 50
    VIEWS = File.join(__dir__, "web")
    # The encoding is given, because a server often has no locale and Ruby would expect ASCII.
    READ = ->(name) { File.read(File.join(VIEWS, name), encoding: Encoding::UTF_8) }
    TEMPLATES = %w[layout index job].to_h { |name| [name, ERB.new(READ["#{name}.erb"], trim_mode: "-")] }.freeze
    STYLE = READ["style.css"].freeze
    private_constant :VIEWS, :READ, :TEMPLATES, :STYLE
    SECURITY_HEADERS = {
      "cache-control" => "no-store",
      "content-security-policy" => "default-src 'none'; style-src 'self'; form-action 'self'; frame-ancestors 'self'",
      "x-content-type-options" => "nosniff"
    }.freeze

    def self.call(env) = new(env).call

    def initialize(env)
      @request = Rack::Request.new(env)
    end

    def call
      case [@request.request_method, @request.path_info]
      in ["GET", "" | "/"] then index
      in ["GET", "/style.css"] then respond(200, STYLE, "text/css")
      in ["GET", "/metrics"] then respond(200, Metrics.new(broker).to_s, "text/plain; version=0.0.4")
      in ["GET", %r{\A/jobs/([^/]+)\z}] then show(id_from_path)
      in ["POST", %r{\A/jobs/([^/]+)/retry\z}] then retry_job(id_from_path)
      else not_found
      end
    rescue RedisClient::Error
      respond(503, "Redis is unavailable", "text/plain")
    end

    private

    def index
      chosen = @request.params["status"]
      status = Broker::STATUSES.include?(chosen) ? chosen : "processing"
      page("index", "Overview", refresh: true, status:, stats: broker.stats, queues: broker.queues,
                                busy_lanes: broker.busy_lanes, jobs: broker.list(status, limit: LIMIT))
    end

    def show(id)
      job = broker.find(id)
      job ? page("job", job.name, job:) : not_found
    end

    def retry_job(id)
      return respond(403, "This request came from another site", "text/plain") unless same_origin?
      return respond(409, "Only a dead job can be retried", "text/plain") unless broker.retry(id)

      [303, { "location" => path("/jobs/#{id}") }, []]
    end

    # Browsers tell where a form was sent from. Sec-Fetch-Site is missing on plain HTTP, Origin is not.
    def same_origin?
      site = @request.get_header("HTTP_SEC_FETCH_SITE")
      return site == "same-origin" if site

      origin = @request.get_header("HTTP_ORIGIN")
      !origin.nil? && URI(origin).host == @request.host
    rescue URI::InvalidURIError
      false
    end

    def not_found = respond(404, "Not found", "text/plain")

    def id_from_path = utf8(Rack::Utils.unescape_path(@request.path_info.split("/")[2]))

    def page(template, title, refresh: false, **locals)
      content = render(template, **locals)
      respond(200, render("layout", title:, refresh:, content:), "text/html; charset=utf-8")
    end

    def render(template, **locals)
      context = binding
      locals.each { |name, value| context.local_variable_set(name, value) }
      TEMPLATES.fetch(template).result(context)
    end

    def respond(status, body, type) = [status, { "content-type" => type, **SECURITY_HEADERS }, [body]]

    def broker = Onelane.broker

    def path(path = "/") = "#{utf8(@request.script_name)}#{path}"

    # Rack gives the path as bytes.
    def utf8(text) = text.dup.force_encoding(Encoding::UTF_8).scrub

    def job_path(job) = path("/jobs/#{ERB::Util.url_encode(job.id)}")

    def h(text) = ERB::Util.html_escape(text)

    def lanes(names)
      names.empty? ? "none" : names.map { |name| %(<span class="lane">#{h(name)}</span>) }.join(" ")
    end

    def timestamp(time) = time ? time.strftime("%Y-%m-%d %H:%M:%S UTC") : "–"

    def duration(seconds)
      return "#{(seconds * 1000).round} ms" if seconds < 1

      seconds < 120 ? "#{seconds.round(1)} s" : "#{(seconds / 60).round} min"
    end

    # What a reader of the list wants to know first depends on the status.
    def moment(job)
      return "starts #{timestamp(job.run_at)}" if job.run_at
      return "failed #{timestamp(job.finished_at)}" if job.status == "dead"
      return "on #{job.worker}" if job.worker

      "created #{timestamp(job.created_at)}"
    end
  end
end
