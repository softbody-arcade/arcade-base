local M = {}
local tag = 'arcade-pump'
local wrapperName = 'extensions_mcp_server_onUpdate_overwrite'
local originalName = 'extensions_mcp_server_onUpdate'
local armedPort, matched, lastState

local function say(state, msg)
  if state ~= lastState then
    lastState = state
    log('I', tag, msg)
  end
end

local function original(wrapper)
  local i = 1
  while true do
    local name, value = debug.getupvalue(wrapper, i)
    if not name then return nil end
    if name == originalName then
      if type(value) == 'function' and value ~= wrapper then return value end
      return nil
    end
    i = i + 1
  end
end

function M.arm(port)
  matched = false
  if type(port) == 'number' and port == math.floor(port) and port >= 1 and port <= 65535 then
    armedPort = port
    say('armed', 'armed for 127.0.0.1:' .. port)
  else
    armedPort = nil
    say('refused', 'not armed: invalid port')
  end
end

function M.disarm()
  armedPort, matched = nil, false
  say('disarmed', 'disarmed')
end

local function onArmedServer(net)
  if not (net and net.isMPSession and net.isMPSession()) then return false end
  local current = net.getCurrentServer and net.getCurrentServer()
  return type(current) == 'table' and current.ip == '127.0.0.1' and tonumber(current.port) == armedPort
end

function M.onUpdate(dtReal, dtSim, dtRaw)
  if not armedPort then return end
  if not onArmedServer(rawget(_G, 'MPCoreNetwork')) then
    if matched then
      armedPort, matched = nil, false
      say('revoked', 'session ended or moved; disarmed until the kit arms again')
    else
      say('foreign', 'no session on the armed server; MCP stays blocked')
    end
    return
  end
  matched = true
  local kit = extensions.arcadePlaytestKit
  if not (kit and type(kit.pumpAllowed) == 'function' and kit.pumpAllowed()) then
    say('denied', 'the kit does not allow pumping; MCP stays blocked')
    return
  end
  local server = extensions.mcp_server
  local wrapper = rawget(_G, wrapperName)
  if not server or type(wrapper) ~= 'function' or server.onUpdate ~= wrapper then
    say('unwrapped', 'mcp_server is not wrapped by BeamMP; nothing to drive')
    return
  end
  local fn = original(wrapper)
  if not fn then
    say('missing', 'original mcp_server.onUpdate not found; MCP stays blocked')
    return
  end
  say('pumping', 'driving mcp_server.onUpdate on the armed server')
  fn(dtReal, dtSim, dtRaw)
end

function M.onExtensionLoaded()
  setExtensionUnloadMode(M, 'manual')
end

return M
