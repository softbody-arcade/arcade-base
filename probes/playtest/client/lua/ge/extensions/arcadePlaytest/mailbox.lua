local M = {}
local path = 'settings/arcade-playtest/'

function M.new(fs, ident)
  local current, lastPoll, counter = nil, nil, 0
  local self = {}
  function self:poll()
    local now = fs.now()
    if lastPoll and now - lastPoll < 0.5 then return end
    lastPoll = now
    local text = fs.read(path .. 'mailbox.json')
    local ok, value = pcall(fs.decode, text)
    if ok and type(value) == 'table' and value.run == ident.run and value.launch == ident.launch then current = value else current = nil end
  end
  function self:leaseOk()
    return current ~= nil and type(current.heartbeat) == 'number' and fs.now() - current.heartbeat < 10
  end
  function self:goFor(attempt)
    local go = current and current.go
    return self:leaseOk() and type(go) == 'table' and go.attempt == attempt and type(go['until']) == 'number' and fs.now() < go['until']
  end
  for _, name in ipairs({'joinNow', 'startNow', 'leaveNow', 'over'}) do
    self[name] = function() return current ~= nil and current[name] == true end
  end
  function self:signaled(role, name)
    local signals = current and current.signals
    local group = type(signals) == 'table' and signals[role]
    return type(group) == 'table' and group[name] == true or false
  end
  function self:store() return current and type(current.store) == 'table' and current.store or {} end
  function self:requestState(id)
    local requests = current and current.requests
    local value = type(requests) == 'table' and requests[id]
    if type(value) == 'table' then return value end
  end
  local function record(fields)
    local copy = {}
    for k, v in pairs(fields) do copy[k] = v end
    copy.run, copy.launch = ident.run, ident.launch
    return copy
  end
  function self:append(entry)
    counter = counter + 1
    local value = record(entry)
    value.id, value.at = ident.launch .. '-' .. counter, fs.now()
    local filename = path .. 'requests.jsonl'
    fs.write(filename, (fs.read(filename) or '') .. fs.encode(value) .. '\n')
    return value.id
  end
  function self:writeStatus(fields)
    local value = record(fields); value.at = fs.now()
    fs.write(path .. 'status.json', fs.encode(value))
  end
  function self:writeOutcome(fields) fs.write(path .. 'outcome.json', fs.encode(record(fields))) end
  function self:writeMeta(fields) fs.write(path .. 'meta.json', fs.encode(record(fields))) end
  return self
end
return M
