-- ARGV: root, lease, then id and token of every job
-- Returns the ids whose lease is no longer held.
local expires_at, lost = timestamp(now() + tonumber(ARGV[2])), {}
for i = 3, #ARGV, 2 do
  if holds_lease(ARGV[i], ARGV[i + 1]) then
    redis.call('ZADD', PROCESSING, 'XX', expires_at, ARGV[i])
  else
    lost[#lost + 1] = ARGV[i]
  end
end
return lost
