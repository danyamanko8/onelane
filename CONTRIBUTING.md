# Contributing

Bug reports and pull requests are welcome. For a larger change, please open an issue first.

## Setup

```bash
docker run --rm -d -p 6379:6379 redis:8-alpine
bundle install
bundle exec rake
```

`rake` runs the specs and RuboCop. The specs use `redis://localhost:6379/15`, or `TEST_REDIS_URL`. Each example has a
namespace of its own and deletes it at the end.

## What a change needs

- A spec that fails without it. Changes of the Lua scripts are tested on a real Redis, not on mocks.
- A run of `spec/integration/random_events_spec.rb` when it touches the order of jobs or their lanes.
- A line in the *Unreleased* part of [CHANGELOG.md](CHANGELOG.md).

[docs/how-it-works.md](docs/how-it-works.md) explains the design.

## Trying it out

```bash
ruby -Ilib examples/enqueue.rb
bundle exec exe/onelane work -r ./examples/jobs.rb
bundle exec puma -I lib examples/config.ru # the dashboard, on port 9292
```
