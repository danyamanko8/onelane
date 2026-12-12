# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## 0.1.0

The first version as a gem. The earlier code was an application with an HTTP API, it is in the history of the
repository.

### Added

- Lanes: jobs in the same lane run one at a time and in order.
- Leases, recovery of jobs of crashed workers, retries with backoff, dead jobs.
- Named queues, batches, cron, unique jobs, rate limits and expiring jobs.
- Adapter for Active Job.
- The `onelane` command, the dashboard, JSON logs and Prometheus metrics.
