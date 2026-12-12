-- ARGV: root, token, worker, lease, retention of expired jobs, queues in the order of priority...
-- Returns the claimed job as a flat hash, or nil when nothing can run now.
-- Work left over by a limit below is done by the next claim, so no script blocks Redis for long.
local BATCH = 100
local MAX_SKIPPED = 1000
local claimed_at = now()

for _, id in ipairs(redis.call('ZRANGEBYSCORE', SCHEDULED, '-inf', timestamp(claimed_at), 'LIMIT', 0, BATCH)) do
  redis.call('ZREM', SCHEDULED, id)
  start_waiting(id)
end

-- Returns how many jobs may start now, and when the next place becomes free.
local function places(limiter, limit, period)
  local key = starts_key(limiter)
  redis.call('ZREMRANGEBYSCORE', key, '-inf', timestamp(claimed_at - period))
  local oldest = redis.call('ZRANGE', key, 0, 0, 'WITHSCORES')[2]
  return limit - redis.call('ZCARD', key), (oldest and tonumber(oldest) or claimed_at) + period
end

-- Lets as many jobs of a limiter go as it has places, and looks at it again when the next one is free.
for _, limiter in ipairs(redis.call('ZRANGEBYSCORE', LIMITERS, '-inf', timestamp(claimed_at), 'LIMIT', 0, BATCH)) do
  local waiting = limited_key(limiter)
  local sample = first(waiting)
  redis.call('ZREM', LIMITERS, limiter)
  if sample then
    local rule = redis.call('HMGET', job_key(sample), 'limit', 'limit_period')
    local free, next_free_at = places(limiter, tonumber(rule[1]), tonumber(rule[2]))
    if free > 0 then
      for _, id in ipairs(redis.call('ZRANGE', waiting, 0, math.min(free, BATCH) - 1)) do
        redis.call('ZREM', waiting, id)
        offer(id)
      end
      if free > BATCH then next_free_at = claimed_at end
    end
    if first(waiting) then redis.call('ZADD', LIMITERS, timestamp(next_free_at), limiter) end
  end
end

local function expired(key)
  local expires_at = redis.call('HGET', key, 'expires_at')
  return expires_at and tonumber(expires_at) <= claimed_at
end

-- Takes a place of the limiter, or sets the job aside until there is one.
local function within_limit(id, key)
  local rule = redis.call('HMGET', key, 'limiter', 'limit', 'limit_period', 'sequence')
  if not rule[1] then return true end

  local free, next_free_at = places(rule[1], tonumber(rule[2]), tonumber(rule[3]))
  if free > 0 then
    redis.call('ZADD', starts_key(rule[1]), timestamp(claimed_at), id .. ':' .. ARGV[2])
    redis.call('EXPIRE', starts_key(rule[1]), math.ceil(tonumber(rule[3])))
    return true
  end

  redis.call('ZADD', limited_key(rule[1]), rule[4], id)
  redis.call('ZADD', LIMITERS, 'NX', timestamp(next_free_at), rule[1])
  return false
end

local function claim(id, key, lanes)
  local limiter = redis.call('HGET', key, 'limiter')
  if limiter then redis.call('ZREM', limited_key(limiter), id) end
  redis.call('ZREM', PENDING, id)
  for _, lane in ipairs(lanes) do redis.call('HSET', LANE_OWNERS, lane, id) end
  redis.call('ZADD', PROCESSING, timestamp(claimed_at + tonumber(ARGV[4])), id)
  redis.call('HINCRBY', key, 'attempts', 1)
  redis.call('HSET', key,
    'status', 'processing', 'token', ARGV[2], 'worker', ARGV[3], 'started_at', timestamp(claimed_at))
  return redis.call('HGETALL', key)
end

local skipped = 0
for i = 6, #ARGV do
  local ready = ready_key(ARGV[i])
  local id = first(ready)

  while id and skipped < MAX_SKIPPED do
    local key = job_key(id)
    local lanes = job_lanes(key)
    redis.call('ZREM', ready, id)

    if expired(key) then
      redis.call('HINCRBY', COUNTERS, 'expired', 1)
      finish(id, 'expired', ARGV[5])
    -- An older job may have returned to a lane since this one became ready. It is offered again later.
    elseif can_run(id, lanes) and within_limit(id, key) then
      return claim(id, key, lanes)
    end
    skipped = skipped + 1
    id = first(ready)
  end
end
return nil
