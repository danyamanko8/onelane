-- Hands back a job the worker could not finish before it stopped. The attempt does not count.
-- ARGV: root, id, token
if not holds_lease(ARGV[2], ARGV[3]) then return 0 end

redis.call('HINCRBY', job_key(ARGV[2]), 'attempts', -1)
leave(ARGV[2])
start_waiting(ARGV[2])
return 1
