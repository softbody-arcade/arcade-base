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
    if ok and type(value) == 'table' and type(ident.run) == 'string' and ident.run ~= '' and type(ident.launch) == 'string' and ident.launch ~= '' and value.run == ident.run and value.launch == ident.launch then current = value else current = nil end
  end
  function self:leaseOk()
    if not current or type(current.heartbeat) ~= 'number' then return false end
    local age = fs.now() - current.heartbeat
    return age < 10 and age > -2
  end
  function self:goFor(attempt)
    local go = current and current.go
    return type(attempt) == 'number' and self:leaseOk() and type(go) == 'table' and go.attempt == attempt and type(go['until']) == 'number' and fs.now() < go['until']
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
    local filename = path .. 'requests.jsonl'
    local existing = fs.read(filename)
    if existing == nil then
      if fs.exists and fs.exists(filename) then error('cannot read ' .. filename, 0) end
      existing = ''
    end
    if counter == 0 then
      for line in existing:gmatch('([^\n]+)\n') do
        local ok, value = pcall(fs.decode, line)
        if ok and type(value) == 'table' and type(value.id) == 'string' then
          local prefix = ident.launch .. '-'
          local suffix = value.id:sub(#prefix + 1)
          if value.id:sub(1, #prefix) == prefix and suffix:match('^%d+$') then
            counter = math.max(counter, tonumber(suffix))
          end
        end
      end
    end
    counter = counter + 1
    local value = record(entry)
    value.id, value.at = ident.launch .. '-' .. counter, fs.now()
    fs.write(filename, existing .. fs.encode(value) .. '\n')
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
