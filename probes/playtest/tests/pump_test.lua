local file = 'probes/playtest/client/lua/ge/extensions/arcadePlaytestPump.lua'
local calls, wrapperCalls, last, logs = 0, 0, nil, {}
local session, server, allowed = false, nil, true
local extensions_mcp_server_onUpdate = function(...) calls = calls + 1; last = {...} end
local function wrapper(...) wrapperCalls = wrapperCalls + 1; return extensions_mcp_server_onUpdate(...) end
local function bare() end
_G.extensions_mcp_server_onUpdate_overwrite = wrapper
extensions = {mcp_server = {onUpdate = wrapper}, arcadePlaytestKit = {pumpAllowed = function() return allowed end}}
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
local good = {ip = '127.0.0.1', port = 30814}
local function armed()
  session, server, allowed = true, good, true
  pump.arm(30814)
end

session, server = true, good
assert(frames(3) == 0, 'not armed')

armed()
assert(frames(3) == 3, 'armed, matching session')
assert(wrapperCalls == 0, 'never calls the wrapper itself')
assert(last[1] == 0.1 and last[2] == 0.2 and last[3] == 0.3)
server = {ip = '127.0.0.1', port = '30814'}
assert(frames(1) == 1, 'port as string')

for name, other in pairs({
  port = {ip = '127.0.0.1', port = 30815},
  loopback = {ip = '127.0.0.2', port = 30814},
  localhost = {ip = 'localhost', port = 30814},
  spaced = {ip = '127.0.0.1 ', port = 30814},
  none = false
}) do
  armed()
  server = other or nil
  assert(frames(2) == 0, 'never matched: ' .. name)
  server = good
  assert(frames(1) == 1, 'a session that was never on the armed server does not revoke: ' .. name)
end
armed(); session = false
assert(frames(2) == 0, 'no session')
session = true
assert(frames(1) == 1)

armed()
allowed = false
assert(frames(3) == 0, 'kit does not allow')
allowed = true
assert(frames(1) == 1, 'kit allows again')
local kit = extensions.arcadePlaytestKit
extensions.arcadePlaytestKit = nil
assert(frames(1) == 0, 'no kit')
extensions.arcadePlaytestKit = {}
assert(frames(1) == 0, 'kit without pumpAllowed')
extensions.arcadePlaytestKit = kit
assert(frames(1) == 1)

for name, ended in pairs({
  ['session ends'] = function() session = false end,
  ['other port'] = function() server = {ip = '127.0.0.1', port = 30815} end,
  ['other address'] = function() server = {ip = '127.0.0.2', port = 30814} end,
  ['no server'] = function() server = nil end
}) do
  armed()
  assert(frames(1) == 1)
  ended()
  assert(frames(2) == 0, name)
  session, server = true, good
  assert(frames(3) == 0, 'stays off on reconnect until armed again: ' .. name)
  pump.arm(30814)
  assert(frames(1) == 1, 'arm again: ' .. name)
end

armed()
extensions.mcp_server.onUpdate = function() end
assert(frames(2) == 0, 'BeamMP wrapper not in place: nothing to drive')
extensions.mcp_server.onUpdate = wrapper
assert(frames(1) == 1)
local saved = _G.extensions_mcp_server_onUpdate_overwrite
_G.extensions_mcp_server_onUpdate_overwrite = bare
extensions.mcp_server.onUpdate = bare
assert(frames(1) == 0, 'wrapper without the original handler')
_G.extensions_mcp_server_onUpdate_overwrite = saved
extensions.mcp_server.onUpdate = wrapper
assert(frames(1) == 1)
assert(wrapperCalls == 0)

pump.disarm()
assert(frames(3) == 0, 'disarmed')

for _, bad in ipairs({30814.5, 0, -1, 65536, '30814', 'x', true, {}, 0/0, math.huge}) do
  armed()
  pump.arm(bad)
  assert(frames(1) == 0, 'unarmed after ' .. tostring(bad))
end
pump.arm(nil)
assert(frames(1) == 0)
armed()
pump.arm(30815)
assert(frames(1) == 0, 'rearming replaces the port')
armed()
pump.arm(30.5)
assert(frames(1) == 0, 'invalid arm clears an earlier arm')
pump.disarm()

assert(#logs > 0)
for _, l in ipairs(logs) do assert(l.tag == 'arcade-pump') end
local before = #logs
armed()
frames(50)
assert(#logs - before <= 3, 'state changes are logged once each, not per frame')
pump.disarm()
local after = #logs
frames(50)
assert(#logs == after, 'no logging while disarmed')
print('pump tests passed')
