-- Gives a dead job a fresh set of attempts at the end of the queue.
-- ARGV: root, id
local id, key = ARGV[2], job_key(ARGV[2])
if redis.call('HGET', key, 'status') ~= 'dead' then return 0 end

redis.call('ZREM', DEAD, id)
redis.call('PERSIST', key)
redis.call('HDEL', key, 'error', 'finished_at', 'started_at', 'expires_at')
redis.call('HSET', key, 'attempts', 0, 'sequence', redis.call('HINCRBY', COUNTERS, 'enqueued', 1))
start_waiting(id)
return 1
