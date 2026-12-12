<div align="center">

# Onelane

**Background jobs for Ruby, where jobs that must not overlap never do.**

[![CI](https://github.com/danyamanko8/onelane/actions/workflows/ci.yml/badge.svg)](https://github.com/danyamanko8/onelane/actions/workflows/ci.yml)
[![Ruby 3.3+](https://img.shields.io/badge/ruby-3.3%2B-CC342D?logo=ruby&logoColor=white)](onelane.gemspec)
[![Redis 7+](https://img.shields.io/badge/redis-7%2B-FF4438?logo=redis&logoColor=white)](https://redis.io)
[![License: MIT](https://img.shields.io/badge/license-MIT-2563eb)](LICENSE)

[Quick start](#quick-start) ·
[Features](#features) ·
[Rails](#rails) ·
[Dashboard](#dashboard) ·
[Compared with Sidekiq](#compared-with-sidekiq) ·
[How it works](docs/how-it-works.md)

</div>

Two syncs of one account at the same time corrupt its data. Two charges of one order take the money twice.
The usual answer is a lock inside the job, and then jobs hold threads while they wait, or run out of order.

In Onelane a job names its **lane** instead. Jobs in the same lane run one at a time and in the order they were
enqueued, on any number of threads, processes and servers. Everything else runs in parallel. A job that has to wait
takes no thread.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/lanes-dark.svg">
    <img src="docs/lanes-light.svg" alt="Jobs of one lane run one after another, jobs of different lanes run in parallel" width="760">
  </picture>
</p>

```ruby
class SyncAccountJob
  include Onelane::Job

  lane { |account_id| "account:#{account_id}" }

  def perform(account_id)
    Account.find(account_id).sync
  end
end

SyncAccountJob.perform_async(1)
SyncAccountJob.perform_async(1) # starts after the first one
SyncAccountJob.perform_async(2) # starts right away
```

## Quick start

Onelane needs Ruby 3.3 or newer and Redis 7 or newer. Until the first release on RubyGems, install it from GitHub:

```ruby
# Gemfile
gem "onelane", github: "danyamanko8/onelane"
```

Put the jobs where a worker can load them:

```ruby
# jobs.rb
require "onelane"

class HelloJob
  include Onelane::Job

  def perform(name) = puts("Hello, #{name}!")
end
```

Enqueue one and start a worker:

```bash
bundle exec ruby -r ./jobs.rb -e 'HelloJob.perform_async("Ann")'
bundle exec onelane work -r ./jobs.rb
```

Redis is taken from `REDIS_URL`, or `redis://localhost:6379/0`.

## Features

| | |
|---|---|
| **Lanes** | One job at a time per account, order or anything else, in order. A job can be in several lanes at once. |
| **Crash recovery** | A job stays in Redis until it is done. When a worker dies, another one takes its job. |
| **Retries** | Exponential delay with jitter. A job that used up its attempts is kept as dead for 30 days, to look at and retry. |
| **Batches** | Enqueue many jobs together and run one more when all of them have completed. |
| **Cron** | Periodic jobs with no separate scheduler process. Each tick is enqueued once, however many workers run. |
| **Unique jobs** | The same job is not enqueued twice. |
| **Rate limits** | At most so many starts per period, for example per customer of an API. |
| **Expiring jobs** | A job that could not start in time is dropped. |
| **Named queues** | Served in the order of priority. |
| **Dashboard** | Queues, lanes, errors and a retry button, as a Rack app. |
| **Operations** | JSON logs, Prometheus metrics, graceful shutdown, pause and resume by signal. |
| **Active Job** | Works as a queue adapter of Rails. |

### Options of a job

```ruby
class ImportFeedJob
  include Onelane::Job

  queue "low"
  max_attempts 5
  unique_for 600                                          # seconds, or until the job has finished
  expires_in 3600
  rate_limit(30, per: 60) { |supplier_id, _page| supplier_id }
  lane { |supplier_id, _page| "supplier:#{supplier_id}" }

  def perform(supplier_id, page) = Supplier.find(supplier_id).import(page)
end

ImportFeedJob.perform_async(7, 1)
ImportFeedJob.perform_in(300, 7, 1)
ImportFeedJob.perform_at(Time.new(2027, 1, 1), 7, 1)
ImportFeedJob.set(queue: "critical", max_attempts: 1).perform_async(7, 1)
```

`perform_async` returns the id of the job, or `nil` when the job is a duplicate. Arguments are stored as JSON.

### Batches

```ruby
Onelane.batch(on_success: [SendReportJob, report.id]) do
  report.rows.each { |row| ImportRowJob.perform_async(row.id) }
end
```

All jobs of a batch are stored in one transaction, or none of them when something fails. `SendReportJob` starts when
every one has completed. A dead job holds the batch until it is retried.

### Cron and settings

```ruby
Onelane.configure do |config|
  config.redis_url   = ENV.fetch("REDIS_URL")
  config.concurrency = 10
  config.queues      = %w[critical default low]

  config.cron "0 3 * * * Europe/Kyiv", CleanUpJob
  config.cron "*/5 * * * *", RefreshRatesJob, "EUR"
end
```

In a Rails initializer give the name of the class as a string, `config.cron "0 3 * * *", "CleanUpJob"`, because classes
of the application are not loaded yet. A mistake in the schedule stops the worker when it starts.

<details>
<summary>All settings</summary>

| Setting | Default | Meaning |
|---|---|---|
| `redis_url` | `REDIS_URL` | Where the jobs are kept. |
| `namespace` | `onelane` | Prefix of every key, so several applications can share one Redis. |
| `concurrency` | `5` | Threads of one worker process. |
| `queues` | `["default"]` | Queues this worker serves, the most important first. |
| `lease` | `30` | Seconds after which the job of a silent worker goes to another one. |
| `poll_interval` | `1` | Seconds between two looks at an empty queue. |
| `shutdown_timeout` | `25` | Seconds for running jobs to finish on exit. |
| `keep_completed` | 1 day | Seconds a completed job stays in Redis. Lower it when you run millions a day. |
| `keep_dead` | 30 days | The same for a dead job. |
| `logger` | JSON to stdout | Any `Logger`. |

</details>

## Rails

```ruby
# config/application.rb
config.active_job.queue_adapter = :onelane
```

The adapter needs Rails 7.2 or newer.

```ruby
class SyncAccountJob < ApplicationJob
  extend Onelane::Lanes

  lane { |account| "account:#{account.id}" }

  def perform(account) = account.sync
end
```

```bash
bundle exec onelane work -r . -q critical,default -c 10
```

Lanes, queues, delays and `retry_on` work with Active Job. Cron, batches, unique jobs, rate limits and expiring jobs
need `Onelane::Job`, which you can include in a class of a Rails application too.

The worker boots the application and runs every job inside the Rails reloader. With Kamal it is one more role:

```yaml
# config/deploy.yml
servers:
  web:
    - 192.0.2.10
  jobs:
    hosts:
      - 192.0.2.11
    cmd: bundle exec onelane work -r .
```

Kamal stops a container after 30 seconds, so the default `shutdown_timeout` of 25 leaves time to finish or hand back
the running jobs.

## Dashboard

<p align="center"><img src="docs/dashboard.png" alt="Overview of the dashboard: jobs by status, busy lanes, queues and running jobs" width="860"></p>

```ruby
# config/routes.rb
require "onelane/web"

authenticate :user, ->(user) { user.admin? } do # Devise, or any other check
  mount Onelane::Web => "/jobs"
end
```

> [!WARNING]
> The dashboard shows the arguments of jobs and has no login of its own. Always mount it behind yours.

Metrics for Prometheus are at `/jobs/metrics`: jobs by status, ready jobs and waiting time of every queue, and totals.

The same data is available from the command line, as JSON:

```bash
onelane stats
onelane list dead | jq '.[].error'
onelane retry 1d83c50c-4c58-4b43-85ab-53e4192769c4
```

## Compared with Sidekiq

[Sidekiq](https://sidekiq.org) is the standard of the Ruby world, proven over many years, and Onelane is not affiliated
with it. This is what each edition has out of the box:

| | Onelane | Sidekiq | Pro | Enterprise |
|---|:---:|:---:|:---:|:---:|
| Retries, scheduled jobs, dashboard, Active Job | ✅ | ✅ | ✅ | ✅ |
| Jobs survive a killed worker | ✅ | – | ✅ | ✅ |
| Batches | ✅ | – | ✅ | ✅ |
| Expiring jobs | ✅ | – | ✅ | ✅ |
| Periodic jobs | ✅ | – | – | ✅ |
| Unique jobs | ✅ | – | – | ✅ |
| Rate limits | ✅ | – | – | ✅ |
| One at a time and in order per key | ✅ | – | – | mutex only¹ |
| Nested batches, more callbacks, search | – | – | ✅ | ✅ |
| Encryption, multi-process, historical metrics | – | – | – | ✅ |

<sub>¹ A concurrent limiter of size 1 keeps jobs apart, but not in order, and a waiting job holds a thread or is
rescheduled.</sub>

Choose Sidekiq when you need its ecosystem, its support or what is in the last two rows. Onelane is for the case where
the order and exclusivity of jobs are the hard part.

## What is guaranteed

- **A lane is never shared.** Every change of the queue is one Lua script in Redis, so no two workers can take jobs of
  one lane. A worker that lost its lease cannot finish the job for the new owner.
- **A job runs at least once.** After a crash a job is performed again, so `perform` has to be safe to repeat.
- **A lane is held through a lease.** A process that freezes for longer than `lease` and then wakes up is no longer the
  owner, but Ruby cannot interrupt what it is already doing. For money, also pass an idempotency key.
- **An idle worker looks for jobs once a second.** Each thread does it on its own, so with 5 threads a job waits about
  a fifth of a second. Lower `poll_interval` if that is too long.
- **A failed job leaves its lane** until its next attempt, so one broken job does not block the others.
- **Durability is that of Redis.** Turn on AOF and set `maxmemory-policy noeviction`.

## Performance

`benchmark/throughput.rb` with empty jobs, enqueued by one thread and performed by 10 threads of one process. Redis runs
on the same Apple M4, Ruby is 4.0.10.

| | Enqueued per second | Performed per second |
|---|---:|---:|
| No lanes | 9,600 | 14,500 |
| 100 lanes | 9,600 | 13,200 |
| All 20,000 jobs in one lane | 9,600 | 4,600 |

A worker never looks through waiting jobs, so a long lane does not slow the others down.
[How it works](docs/how-it-works.md) explains why.

## Development

```bash
docker run --rm -d -p 6379:6379 redis:8-alpine
bundle install
bundle exec rake
```

The specs use a real Redis and real worker processes, which they kill. One of them takes
400 jobs through random failures, crashes, limits and delays and checks that no lane is ever held twice. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
