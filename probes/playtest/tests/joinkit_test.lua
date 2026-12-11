package.path = 'probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local jk = require('arcadePlaytest/joinkit')
local base = {run='r1', role='second', kind='extra', launch='L1', launcherPort=4444, serverPort=30814, serverName='arcade playtest', suite='demo', invocation='i1', late=false, start='synced', resumeAt=nil, expires=0, once=false}
local ctx = {now=1000, args={'-nosteam','-arcadeLaunch','L1'}, launcherIp=nil, launcherPort=nil, leaseOk=true}
local function changed(field, value)
  local copy = {}
  for k,v in pairs(base) do copy[k] = v end
  copy[field] = value
  return copy
end
local function check(req, context, expected, reason, name)
  assert(select(1, jk.validate(req, context)) == expected, name .. ': result')
  assert(select(2, jk.validate(req, context)) == reason, name .. ': reason')
end
check(base, ctx, true, nil, [=[check(base, ctx, true)]=])
check(nil, ctx, false, 'no request', [=[check(nil, ctx, false, 'no request')]=])
for _, field in ipairs({'run','role','kind','launch','serverName','start'}) do
  check(changed(field, nil), ctx, false, 'malformed request', [=[check(changed(field, nil), ctx, false, 'malformed request')]=])
  check(changed(field, 1), ctx, false, 'malformed request', [=[check(changed(field, 1), ctx, false, 'malformed request')]=])
end
for _, field in ipairs({'launcherPort','serverPort','expires'}) do
  check(changed(field, nil), ctx, false, 'malformed request', [=[check(changed(field, nil), ctx, false, 'malformed request')]=])
  check(changed(field, 'x'), ctx, false, 'malformed request', [=[check(changed(field, 'x'), ctx, false, 'malformed request')]=])
end
for _, field in ipairs({'late','once'}) do
  check(changed(field, nil), ctx, false, 'malformed request', [=[check(changed(field, nil), ctx, false, 'malformed request')]=])
  check(changed(field, 'x'), ctx, false, 'malformed request', [=[check(changed(field, 'x'), ctx, false, 'malformed request')]=])
end
for _, field in ipairs({'suite','invocation','resumeAt'}) do
  check(changed(field, nil), ctx, true, nil, [=[check(changed(field, nil), ctx, true)]=])
  check(changed(field, 1), ctx, false, 'malformed request', [=[check(changed(field, 1), ctx, false, 'malformed request')]=])
end
check(changed('kind','guest'), ctx, false, 'malformed request', [=[check(changed('kind','guest'), ctx, false, 'malformed request')]=])
check(changed('auth','guest'), ctx, true, nil, 'explicit extra guest')
check(changed('auth','account'), ctx, false, 'malformed request', 'extra account refused')
check(changed('auth',true), ctx, false, 'malformed request', 'invalid auth type')
check(changed('auth','anonymous'), ctx, false, 'malformed request', 'invalid auth value')
check(changed('managed',true), ctx, false, 'malformed request', 'managed extra refused')
local primary = changed('kind','own')
for _, auth in ipairs({'account','guest'}) do
  primary.auth = auth
  primary.managed = true
  check(primary, ctx, true, nil, 'managed primary ' .. auth)
end
for _, value in ipairs({-1, 0/0, math.huge}) do
  check(changed('expires', value), ctx, false, 'malformed request', 'invalid expiry ' .. tostring(value))
end
for _, case in ipairs({{'launcherPort', 4444.5}, {'launcherPort', 0}, {'launcherPort', 65536}, {'serverPort', -3}, {'serverPort', 30814.5}}) do
  check(changed(case[1], case[2]), ctx, false, 'malformed request', case[1] .. ' ' .. case[2])
end
local function context(changes)
  local copy = {}
  for k,v in pairs(ctx) do copy[k] = v end
  for k,v in pairs(changes) do copy[k] = v end
  return copy
end
local noNow = context({})
noNow.now = nil
check(changed('expires',1001), noNow, false, 'expired', 'missing now')
check(base, context({launcherPort=false}), false, 'launcherPort', 'false launcher port')
check(base, context({leaseOk=false}), false, 'expired', [=[check(base, context({leaseOk=false}), false, 'expired')]=])
check(changed('expires',1000), ctx, false, 'expired', [=[check(changed('expires',1000), ctx, false, 'expired')]=])
check(changed('expires',1001), ctx, true, nil, [=[check(changed('expires',1001), ctx, true)]=])
for _, args in ipairs({{}, {'-arcadeLaunch','L2'}, {'-arcadeLaunch'}}) do check(base, context({args=args}), false, 'launch mismatch', [=[check(base, context({args=args}), false, 'launch mismatch')]=]) end
check(base, context({args={'-arcadeLaunch','L1','-mcpremote'}}), false, 'mcpremote', [=[check(base, context({args={'-arcadeLaunch','L1','-mcpremote'}}), false, 'mcpremote')]=])
check(base, context({launcherIp='192.0.2.1'}), false, 'launcherIp', [=[check(base, context({launcherIp='192.0.2.1'}), false, 'launcherIp')]=])
check(base, context({launcherIp='127.0.0.1'}), true, nil, [=[check(base, context({launcherIp='127.0.0.1'}), true)]=])
check(base, context({launcherIp='localhost'}), false, 'launcherIp', [=[check(base, context({launcherIp='localhost'}), false, 'launcherIp')]=])
check(changed('launcherPort',4446), ctx, false, 'launcherPort', [=[check(changed('launcherPort',4446), ctx, false, 'launcherPort')]=])
check(changed('launcherPort',4446), context({launcherPort=4446}), true, nil, [=[check(changed('launcherPort',4446), context({launcherPort=4446}), true)]=])
check(changed('launcherPort',4446), context({launcherPort=4444}), false, 'launcherPort', [=[check(changed('launcherPort',4446), context({launcherPort=4444}), false, 'launcherPort')]=])
check(changed('expires',1000), context({args={}}), false, 'expired', [=[check(changed('expires',1000), context({args={}}), false, 'expired')]=])
assert(jk.argValue({'-a','x','-b'}, '-a') == 'x', 'argValue finds value')
assert(jk.argValue({'-a'}, '-a') == nil, 'argValue missing value')
assert(jk.argValue({}, '-a') == nil, 'argValue missing flag')
print('joinkit tests passed')
