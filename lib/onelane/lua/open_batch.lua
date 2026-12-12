-- ARGV: root, batch, retention, delay of the last job, the last job as a JSON list of names and values
local key = ROOT .. 'batch:' .. ARGV[2]
redis.call('HSET', key, 'remaining', 0, 'retention', ARGV[3], 'delay', ARGV[4], 'on_success', ARGV[5])
redis.call('EXPIRE', key, ARGV[3])
