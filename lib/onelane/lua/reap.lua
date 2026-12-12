-- Takes jobs back from workers that stopped renewing their leases. The attempt counts,
-- so a job that kills its worker every time ends up dead instead of looping forever.
-- ARGV: root, retention
local lost = redis.call('ZRANGEBYSCORE', PROCESSING, '-inf', timestamp(now()), 'LIMIT', 0, 100)
for _, id in ipairs(lost) do
  redis.call('HINCRBY', COUNTERS, 'failed', 1)
  if attempts_left(id) then
    leave(id)
    start_waiting(id)
  else
    bury(id, 'Lease expired: the worker stopped responding', tonumber(ARGV[2]))
  end
end
return lost
