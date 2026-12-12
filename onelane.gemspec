# frozen_string_literal: true

require_relative "lib/onelane/version"

Gem::Specification.new do |spec|
  spec.name = "onelane"
  spec.version = Onelane::VERSION
  spec.authors = ["Danylo Manko"]
  spec.summary = "Background jobs on Redis with lanes: jobs in the same lane run one at a time"
  spec.description = "A background job processor for Ruby. Jobs in the same lane never run at the same time, " \
                     "whichever worker, process or server they are on. Recovers jobs of crashed workers, " \
                     "retries with backoff, has a dashboard and an Active Job adapter."
  spec.homepage = "https://github.com/danyamanko8/onelane"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.metadata = {
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*", "exe/*", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.bindir = "exe"
  spec.executables = ["onelane"]

  spec.add_dependency "connection_pool", ">= 2.4"
  spec.add_dependency "fugit", ">= 1.11"
  spec.add_dependency "logger", ">= 1.6"
  spec.add_dependency "rack", ">= 3.0"
  spec.add_dependency "redis-client", ">= 0.22"
end
