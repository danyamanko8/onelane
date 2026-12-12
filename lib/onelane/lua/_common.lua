-- Prepended to every script.
--
-- A waiting job is in the sorted set of each of its lanes, ordered by sequence. It is ready when it
-- is first in all of them and none is held by a running job. Ready jobs are in the set of their
-- queue, so a worker takes the first one and never looks through the jobs that have to wait.
--
-- All keys have the same {namespace}, so they live in one cluster slot.
local PENDING, SCHEDULED, PROCESSING, DEAD = KEYS[1], KEYS[2], KEYS[3], KEYS[4]
local LANE_OWNERS, COUNTERS, QUEUES, LIMITERS = KEYS[5], KEYS[6], KEYS[7], KEYS[8]
local ROOT = ARGV[1]

-- The clock of Redis, so leases do not depend on the clocks of the workers.
local function now()
  local time = redis.call('TIME')
  return tonumber(time[1]) + tonumber(time[2]) / 1000000
end

local function timestamp(value)
  return string.format('%.6f', value)
end

local function job_key(id) return ROOT .. 'job:' .. id end
local function lane_key(lane) return ROOT .. 'lane:' .. lane end
local function ready_key(queue) return ROOT .. 'ready:' .. queue end
local function starts_key(limiter) return ROOT .. 'starts:' .. limiter end
local function limited_key(limiter) return ROOT .. 'limited:' .. limiter end

local function job_lanes(key)
  return cjson.decode(redis.call('HGET', key, 'lanes') or '[]')
end

local function first(set)
  return redis.call('ZRANGE', set, 0, 0)[1]
end

local function can_run(id, lanes)
  for _, lane in ipairs(lanes) do
    if redis.call('HEXISTS', LANE_OWNERS, lane) == 1 or first(lane_key(lane)) ~= id then return false end
  end
  return true
end

-- Puts a waiting job into the ready set of its queue if its lanes allow it.
local function offer(id)
  local key = job_key(id)
  if not can_run(id, job_lanes(key)) then return end

  local job = redis.call('HMGET', key, 'queue', 'sequence')
  redis.call('HSET', key, 'ready_at', timestamp(now()))
  redis.call('ZADD', ready_key(job[1]), job[2], id)
end

-- The score is the enqueue sequence, so a returning job gets its old place back.
local function start_waiting(id)
  local key = job_key(id)
  local sequence = redis.call('HGET', key, 'sequence')
  redis.call('HSET', key, 'status', 'pending')
  redis.call('HDEL', key, 'run_at')
  redis.call('ZADD', PENDING, sequence, id)
  for _, lane in ipairs(job_lanes(key)) do redis.call('ZADD', lane_key(lane), sequence, id) end
  offer(id)
end

-- Takes a waiting or running job out of everything that orders jobs and lets the next ones go.
local function leave(id)
  local key = job_key(id)
  local lanes = job_lanes(key)
  local job = redis.call('HMGET', key, 'queue', 'limiter')

  redis.call('ZREM', PENDING, id)
  redis.call('ZREM', PROCESSING, id)
  redis.call('ZREM', ready_key(job[1]), id)
  if job[2] then redis.call('ZREM', limited_key(job[2]), id) end
  redis.call('HDEL', key, 'worker')

  for _, lane in ipairs(lanes) do
    redis.call('ZREM', lane_key(lane), id)
    if redis.call('HGET', LANE_OWNERS, lane) == id then redis.call('HDEL', LANE_OWNERS, lane) end
  end
  for _, lane in ipairs(lanes) do
    local next_id = first(lane_key(lane))
    if next_id then offer(next_id) end
  end
end

-- fields is a flat list of names and values. Returns 0 when the job is a duplicate.
local function create(fields, delay)
  local job = {}
  for i = 1, #fields, 2 do job[fields[i]] = fields[i + 1] end
  local key = job_key(job.id)
  if redis.call('EXISTS', key) == 1 then return 0 end

  if job.unique_key then
    local seconds = math.ceil(tonumber(job.unique_for) + delay)
    if not redis.call('SET', ROOT .. job.unique_key, job.id, 'NX', 'EX', seconds) then return 0 end
  end

  local created_at = now()
  redis.call('HSET', key, unpack(fields))
  redis.call('HSET', key, 'attempts', 0, 'created_at', timestamp(created_at),
    'sequence', redis.call('HINCRBY', COUNTERS, 'enqueued', 1))
  if job.expires_in then
    redis.call('HSET', key, 'expires_at', timestamp(created_at + delay + tonumber(job.expires_in)))
  end
  if job.batch then redis.call('HINCRBY', ROOT .. 'batch:' .. job.batch, 'remaining', 1) end
  redis.call('SADD', QUEUES, job.queue)

  if delay > 0 then
    local run_at = timestamp(created_at + delay)
    redis.call('HSET', key, 'status', 'scheduled', 'run_at', run_at)
    redis.call('ZADD', SCHEDULED, run_at, job.id)
  else
    start_waiting(job.id)
  end
  return 1
end

-- Enqueues the last step of a batch when none of its jobs is left.
local function finish_batch_if_done(batch)
  local key = ROOT .. 'batch:' .. batch
  local state = redis.call('HMGET', key, 'remaining', 'retention', 'delay', 'on_success')
  if tonumber(state[1]) > 0 then
    redis.call('EXPIRE', key, state[2])
    return
  end

  redis.call('DEL', key)
  create(cjson.decode(state[4]), tonumber(state[3]))
end

-- The end of a job that is not coming back, except a dead one that somebody retries.
local function finish(id, status, retention)
  local key = job_key(id)
  leave(id)
  redis.call('HSET', key, 'status', status, 'finished_at', timestamp(now()))
  redis.call('EXPIRE', key, retention)

  local job = redis.call('HMGET', key, 'unique_key', 'batch')
  if job[1] and redis.call('GET', ROOT .. job[1]) == id then redis.call('DEL', ROOT .. job[1]) end
  if job[2] and status ~= 'dead' and redis.call('EXISTS', ROOT .. 'batch:' .. job[2]) == 1 then
    redis.call('HINCRBY', ROOT .. 'batch:' .. job[2], 'remaining', -1)
    finish_batch_if_done(job[2])
  end
end

local function bury(id, message, retention)
  redis.call('HSET', job_key(id), 'error', message)
  finish(id, 'dead', retention)
  redis.call('ZADD', DEAD, timestamp(now()), id)
  redis.call('ZREMRANGEBYSCORE', DEAD, '-inf', timestamp(now() - retention))
end

-- A worker may settle a job only while it holds the job's current lease.
local function holds_lease(id, token)
  local state = redis.call('HMGET', job_key(id), 'status', 'token')
  return state[1] == 'processing' and state[2] == token
end

local function attempts_left(id)
  local counts = redis.call('HMGET', job_key(id), 'attempts', 'max_attempts')
  return tonumber(counts[1]) < tonumber(counts[2])
end
