local M = {}
local LIMIT, GRACE = 2, 0.5
local Ownership = {}
Ownership.__index = Ownership

function M.new(options)
  return setmetatable({sys=options.sys}, Ownership)
end

function Ownership:begin()
  self.snapshot = {}
end

function Ownership:finish()
  self.snapshot = nil
end

local function sockets(self, option, state)
  local snapshot = self.snapshot
  if snapshot and snapshot[option] ~= nil then return snapshot[option] or nil end
  local ok, output = self.sys.run({'ss', option}, LIMIT, GRACE)
  if not ok then
    if snapshot then snapshot[option] = false end
    return nil
  end
  local rows = {}
  for line in output:gmatch('[^\n]+') do
    local phase, localEnd, peerEnd, info = line:match('^%s*(%S+)%s+%d+%s+%d+%s+(%S+)%s+(%S+)%s*(.*)$')
    if phase == state then
      local owners = {}
      for pid in info:gmatch('",pid=(%d+),') do owners[tonumber(pid)] = true end
      rows[#rows + 1] = {localEnd=localEnd, peerEnd=peerEnd, owners=owners}
    end
  end
  if snapshot then snapshot[option] = rows end
  return rows
end

local function named(set, owners)
  for pid in pairs(owners) do set[pid] = true end
end

local function sole(set)
  local pid = next(set)
  if pid and not next(set, pid) then return pid end
end

function Ownership:listener(port)
  local rows = sockets(self, '-ltnpH', 'LISTEN')
  if not rows then return nil, 'cannot list listeners' end
  local pids, unowned, seen = {}, false, false
  for _, row in ipairs(rows) do
    if tonumber(row.localEnd:match(':(%d+)$')) == port then
      seen = true
      if next(row.owners) == nil then unowned = true end
      named(pids, row.owners)
    end
  end
  if not seen then return nil end
  if unowned then return nil, 'incomplete', pids end
  local owner = sole(pids)
  if not owner then return nil, 'listener ownership unclear', pids end
  return owner
end

local function ipv4(endpoint)
  return (endpoint:gsub('^%[::ffff:(.-)%]:', '%1:'))
end

function Ownership:connection(pid, port)
  local rows = sockets(self, '-tnpH', 'ESTAB')
  if not rows then return nil, 'cannot list connections' end
  local target = '127.0.0.1:' .. port
  local pids, incomplete = {}, nil
  for _, game in ipairs(rows) do
    if game.owners[pid] and ipv4(game.peerEnd) == target then
      local found = false
      for _, peer in ipairs(rows) do
        if ipv4(peer.localEnd) == ipv4(game.peerEnd) and ipv4(peer.peerEnd) == ipv4(game.localEnd) then
          found = true
          if next(peer.owners) == nil then incomplete = 'incomplete' else named(pids, peer.owners) end
        end
      end
      if not found then incomplete = 'incomplete' end
    end
  end
  local owner = sole(pids)
  if next(pids) and not owner then return nil, incomplete or 'connection ownership unclear', pids end
  return owner, incomplete
end

function Ownership:serverOk(unit, port)
  local pid = self:listener(port)
  if not pid then return false end
  local ok, result = self.sys.run({'systemctl','--user','show','-p','ActiveState','-p','MainPID','-p','ControlGroup','--',unit}, LIMIT, GRACE)
  if not ok then return false end
  local properties = {}
  for line in result:gmatch('[^\r\n]+') do
    local key, value = line:match('^(%w+)=(.*)$')
    if key then properties[key] = value end
  end
  if properties.ActiveState ~= 'active' then return false end
  if tonumber(properties.MainPID) == pid then return true end
  local group = properties.ControlGroup
  if not group or group == '' or group == '/' then return false end
  ok, result = self.sys.run({'cat', '/proc/' .. pid .. '/cgroup'}, LIMIT, GRACE)
  if not ok then return false end
  for line in result:gmatch('[^\r\n]+') do
    local hierarchy, controllers, path = line:match('^(%d+):([^:]*):(/.*)$')
    if (hierarchy == '0' and controllers == '') or controllers == 'name=systemd' then
      if path == group or path:sub(1,#group+1) == group .. '/' then return true end
    end
  end
  return false
end

return M
