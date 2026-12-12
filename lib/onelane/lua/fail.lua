-- ARGV: root, id, token, error, delay before the next attempt, retention
-- Returns the new status, or nil when the lease is no longer held.
local id = ARGV[2]
if not holds_lease(id, ARGV[3]) then return nil end

redis.call('HINCRBY', COUNTERS, 'failed', 1)
if not attempts_left(id) then
  bury(id, ARGV[4], tonumber(ARGV[6]))
  return 'dead'
end

leave(id)
local run_at = timestamp(now() + tonumber(ARGV[5]))
redis.call('HSET', job_key(id), 'status', 'scheduled', 'error', ARGV[4], 'run_at', run_at)
redis.call('ZADD', SCHEDULED, run_at, id)
return 'scheduled'
