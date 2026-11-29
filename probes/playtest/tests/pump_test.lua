local file = 'probes/playtest/client/lua/ge/extensions/arcadePlaytestPump.lua'
local calls, wrapperCalls, last, logs = 0, 0, nil, {}
local session, server = false, nil
local extensions_mcp_server_onUpdate = function(...) calls = calls + 1; last = {...} end
local function wrapper(...) wrapperCalls = wrapperCalls + 1; return extensions_mcp_server_onUpdate(...) end
_G.extensions_mcp_server_onUpdate_overwrite = wrapper
extensions = {mcp_server = {onUpdate = wrapper}}
MPCoreNetwork = {isMPSession = function() return session end, getCurrentServer = function() return server end}
local modes = {}
setExtensionUnloadMode = function(n, mode) modes[n] = mode end
log = function(level, tag, msg) table.insert(logs, {tag = tag, msg = msg}) end

local pump = dofile(file)
pump.onExtensionLoaded()
assert(modes[pump] == 'manual')

local function frames(n)
  calls = 0
  for _ = 1, n or 1 do pump.onUpdate(0.1, 0.2, 0.3) end
  return calls
end

session, server = true, {ip = '127.0.0.1', port = 30814}
assert(frames(3) == 0, 'not armed')

pump.arm(30814)
assert(frames(3) == 3, 'armed, matching session')
assert(wrapperCalls == 0, 'never calls the wrapper itself')
assert(last[1] == 0.1 and last[2] == 0.2 and last[3] == 0.3)
server = {ip = '127.0.0.1', port = '30814'}
assert(frames(1) == 1, 'port as string')
server = {ip = '127.0.0.1', port = 30815}
assert(frames(2) == 0, 'other port')
server = {ip = '127.0.0.2', port = 30814}
assert(frames(2) == 0, 'other loopback address')
server = {ip = 'localhost', port = 30814}
assert(frames(2) == 0, 'localhost')
server = {ip = '127.0.0.1 ', port = 30814}
assert(frames(1) == 0, 'address must match exactly')
server = nil
assert(frames(2) == 0, 'no current server')
server = {ip = '127.0.0.1', port = 30814}
session = false
assert(frames(2) == 0, 'no session')
session = true
assert(frames(1) == 1, 'back to matching')
extensions.mcp_server.onUpdate = function() end
assert(frames(2) == 0, 'BeamMP wrapper not in place: nothing to drive')
extensions.mcp_server.onUpdate = wrapper
assert(frames(1) == 1)
local saved = _G.extensions_mcp_server_onUpdate_overwrite
_G.extensions_mcp_server_onUpdate_overwrite = function() end
assert(frames(1) == 0, 'wrapper without the original upvalue')
_G.extensions_mcp_server_onUpdate_overwrite = saved
assert(frames(1) == 1)

pump.disarm()
assert(frames(3) == 0, 'disarmed')
assert(wrapperCalls == 0)

for _, bad in ipairs({30814.5, 0, -1, 65536, '30814', 'x', true, {}, 0/0, math.huge}) do
  pump.arm(bad)
  assert(frames(1) == 0, 'unarmed after ' .. tostring(bad))
end
pump.arm(nil)
assert(frames(1) == 0)
pump.arm(30814)
assert(frames(1) == 1)
pump.arm(30815)
assert(frames(1) == 0, 'rearming replaces the port')
pump.arm(30814)
pump.arm(30.5)
assert(frames(1) == 0, 'invalid arm clears an earlier arm')
pump.disarm()

assert(#logs > 0)
for _, l in ipairs(logs) do assert(l.tag == 'arcade-pump') end
local before = #logs
pump.arm(30814)
frames(50)
local added = #logs - before
assert(added <= 3, 'state changes are logged once each, not per frame')
pump.disarm()
local after = #logs
frames(50)
assert(#logs == after, 'no logging while disarmed')
print('pump tests passed')
