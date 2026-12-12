# frozen_string_literal: true

require "onelane/web"
require "rack/test"

RSpec.describe Onelane::Web do
  include Rack::Test::Methods

  let(:broker) { build_broker }
  let(:app) { Rack::URLMap.new("/admin/jobs" => Rack::Lint.new(described_class)) }

  before { Onelane.broker = broker }

  def body = last_response.body

  def bury_job(**)
    enqueue(broker, max_attempts: 1, **)
    broker.claim(worker: "w1").tap { |job| broker.fail(job, error: "boom <b>", retry_in: 0) }
  end

  it "shows the jobs of the chosen status under the path it is mounted at", :aggregate_failures do
    job = bury_job(lanes: ["<i>"])
    get "/admin/jobs/?status=dead"

    expect(last_response.status).to eq(200)
    expect(body).to include("/admin/jobs/jobs/#{job.id}", "/admin/jobs/style.css", "boom &lt;b&gt;", "&lt;i&gt;")
  end

  it "shows the running jobs by default", :aggregate_failures do
    ["/admin/jobs", "/admin/jobs/?status=lost"].each do |path|
      get path
      expect(body).to include("No processing jobs.")
    end
  end

  it "shows one job", :aggregate_failures do
    get "/admin/jobs/jobs/#{enqueue(broker, 'SendMail', args: ['ada@example.com'])}"
    expect(body).to include("SendMail", "ada@example.com")

    get "/admin/jobs/jobs/unknown"
    expect(last_response.status).to eq(404)
  end

  it "shows a job whose id needs escaping" do
    id = enqueue(broker, id: "a/b c")
    get "/admin/jobs/?status=pending"
    get body[%r{/admin/jobs/jobs/[^"]+}]

    expect(body).to include(id)
  end

  it "works on a server without a locale" do
    root = File.expand_path("../../lib", __dir__)
    script = <<~RUBY
      # encoding: utf-8
      require "onelane/web"
      Onelane.configure { |config| config.namespace = #{namespace.inspect} }
      Onelane::Request.new(job_class: "Надіслати", queue: "черга").then { |request| Onelane.broker.enqueue(request) }
      puts Onelane::Web.call(Rack::MockRequest.env_for("/?status=pending")).first
    RUBY
    environment = { "LC_ALL" => "C", "LANG" => "C", "REDIS_URL" => TEST_REDIS_URL }
    output = IO.popen(environment, ["ruby", "-I#{root}", "-e", script], err: %i[child out], &:read)

    expect(output).to eq("200\n")
  end

  describe "retry" do
    let(:job) { bury_job }

    def retry_job(headers) = post("/admin/jobs/jobs/#{job.id}/retry", {}, headers)

    it "puts a dead job back", :aggregate_failures do
      [{ "HTTP_SEC_FETCH_SITE" => "same-origin" }, { "HTTP_ORIGIN" => "http://example.org" }].each do |headers|
        broker.fail(broker.claim(worker: "w1"), error: "boom", retry_in: 0) if broker.find(job.id).status == "pending"
        retry_job(headers)
        expect(last_response.status).to eq(303)
        expect(broker.find(job.id).status).to eq("pending")
      end
    end

    it "refuses a form of another site", :aggregate_failures do
      [{}, { "HTTP_SEC_FETCH_SITE" => "cross-site" }, { "HTTP_SEC_FETCH_SITE" => "same-site" },
       { "HTTP_ORIGIN" => "https://evil.example" }, { "HTTP_ORIGIN" => "null" }].each do |headers|
        retry_job(headers)
        expect(last_response.status).to eq(403)
      end
      expect(broker.find(job.id).status).to eq("dead")
    end

    it "refuses a job that is not dead" do
      post "/admin/jobs/jobs/#{enqueue(broker)}/retry", {}, { "HTTP_SEC_FETCH_SITE" => "same-origin" }

      expect(last_response.status).to eq(409)
    end
  end

  it "exposes metrics for Prometheus" do
    enqueue(broker, queue: 'a"b')
    get "/admin/jobs/metrics"

    expect(body).to include(%(onelane_jobs{status="pending"} 1\n), %(onelane_ready_jobs{queue="a\\"b"} 1\n),
                            "onelane_completed_total 0\n")
  end

  it "answers 503 without details when Redis is down", :aggregate_failures do
    allow(broker).to receive(:stats).and_raise(RedisClient::CannotConnectError, "secret-host:6379")
    get "/admin/jobs"

    expect(last_response.status).to eq(503)
    expect(body).not_to include("secret-host")
  end
end
