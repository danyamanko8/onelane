-- ARGV: root, id, token, retention
if not holds_lease(ARGV[2], ARGV[3]) then return 0 end

redis.call('HDEL', job_key(ARGV[2]), 'error')
redis.call('HINCRBY', COUNTERS, 'completed', 1)
finish(ARGV[2], 'completed', ARGV[4])
return 1
