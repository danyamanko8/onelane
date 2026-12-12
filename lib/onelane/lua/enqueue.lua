-- ARGV: root, delay, then names and values of the job
-- Returns 1 when stored, 0 when it is a duplicate.
local fields = {}
for i = 3, #ARGV do fields[#fields + 1] = ARGV[i] end
return create(fields, tonumber(ARGV[2]))
