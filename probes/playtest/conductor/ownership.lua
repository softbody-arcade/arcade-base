local M = {}
local LIMIT, GRACE = 2, 0.5
local LISTENERS = '-ltunpH'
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
    local protocol
    if option == LISTENERS then
      protocol, line = line:match('^%s*(%S+)%s+(.+)$')
    end
    local phase, localEnd, peerEnd, info = (line or ''):match('^%s*(%S+)%s+%d+%s+%d+%s+(%S+)%s+(%S+)%s*(.*)$')
    if phase and (phase == state or (not state and (protocol == 'tcp' and phase == 'LISTEN'
      or protocol == 'udp' and phase == 'UNCONN'))) then
      local owners = {}
      for pid in info:gmatch('",pid=(%d+),') do owners[tonumber(pid)] = true end
      rows[#rows + 1] = {protocol=protocol, localEnd=localEnd, peerEnd=peerEnd, owners=owners}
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
  local rows = sockets(self, LISTENERS)
  if not rows then return nil, 'cannot list listeners' end
  local pids, unowned, seen = {}, false, false
  for _, row in ipairs(rows) do
    if row.protocol == 'tcp' and tonumber(row.localEnd:match(':(%d+)$')) == port then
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

local function unitProperties(self, unit, managed)
  local argv = {'systemctl', '--user', 'show', '-p', 'ActiveState', '-p', 'MainPID', '-p', 'ControlGroup'}
  if managed then
    for _, key in ipairs({'Id', 'LoadState', 'Transient', 'RemainAfterExit', 'CollectMode', 'Description', 'BindsTo', 'After'}) do
      argv[#argv + 1], argv[#argv + 2] = '-p', key
    end
  end
  argv[#argv + 1], argv[#argv + 2] = '--', unit
  local ok, result = self.sys.run(argv, LIMIT, GRACE)
  if not ok then return nil end
  local properties = {}
  for line in result:gmatch('[^\r\n]+') do
    local key, value = line:match('^(%w+)=(.*)$')
    if key then properties[key] = value end
  end
  return properties
end

local function hasUnit(list, unit)
  for item in (list or ''):gmatch('%S+') do if item == unit then return true end end
  return false
end

function Ownership:serverUnitStatus(claim)
  local p = unitProperties(self, claim.name, true)
  if not p or not p.Id or not p.LoadState then return 'unknown' end
  if p.Id ~= claim.name then return 'foreign' end
  if p.LoadState == 'not-found' then return 'absent' end
  if p.LoadState ~= 'loaded' or not p.Transient or not p.Description then return 'unknown' end
  if p.Transient ~= 'yes' or p.Description ~= 'Arcade playtest server ' .. claim.owner then return 'foreign' end
  return 'owned', p
end

function Ownership:stopServer(claim)
  local status = self:serverUnitStatus(claim)
  if status == 'absent' or status == 'foreign' then return true, status end
  if status ~= 'owned' then return false, 'cannot verify managed server unit ownership' end
  local ok, text = self.sys.run({'systemctl', '--user', 'stop', '--', claim.name}, 60)
  if not ok then return false, text end
  local after, p = self:serverUnitStatus(claim)
  if after == 'owned' and p.ActiveState == 'failed' then
    ok, text = self.sys.run({'systemctl', '--user', 'reset-failed', '--', claim.name}, LIMIT, GRACE)
    if not ok then return false, text end
    after, p = self:serverUnitStatus(claim)
  end
  if after == 'absent' or after == 'foreign' then return true, after end
  if after == 'owned' and p.ActiveState == 'inactive' then return true end
  return false, 'cannot confirm the managed server stopped (state ' .. (p and p.ActiveState or 'unknown') .. ')'
end

local function unitOwnsPid(self, properties, pid)
  if tonumber(properties.MainPID) == pid then return true end
  local group = properties.ControlGroup
  if not group or group:sub(1, 1) ~= '/' or group == '/' then return false end
  local ok, result = self.sys.run({'cat', '/proc/' .. pid .. '/cgroup'}, LIMIT, GRACE)
  if not ok then return false end
  for line in result:gmatch('[^\r\n]+') do
    local hierarchy, controllers, path = line:match('^(%d+):([^:]*):(/.*)$')
    if (hierarchy == '0' and controllers == '') or controllers == 'name=systemd' then
      if path == group or path:sub(1,#group+1) == group .. '/' then return true end
    end
  end
  return false
end

function Ownership:serverOk(unit, port, claim)
  local rows = sockets(self, LISTENERS)
  if not rows then return false end
  local protocols, pids = {}, {}
  for _, row in ipairs(rows) do
    if tonumber(row.localEnd:match(':(%d+)$')) == port then
      if ipv4(row.localEnd) ~= '127.0.0.1:' .. port or not next(row.owners) then return false end
      protocols[row.protocol] = true
      named(pids, row.owners)
    end
  end
  local pid = sole(pids)
  if not (pid and protocols.tcp and protocols.udp) then return false end
  local properties
  if claim then
    if claim.name ~= unit then return false end
    local status
    status, properties = self:serverUnitStatus(claim)
    if status ~= 'owned' then return false end
    if properties.RemainAfterExit ~= 'yes' or properties.CollectMode ~= 'inactive'
      or properties.BindsTo ~= claim.conductor or not hasUnit(properties.After, claim.conductor) then return false end
  else
    properties = unitProperties(self, unit)
  end
  return properties ~= nil and properties.ActiveState == 'active' and unitOwnsPid(self, properties, pid)
end

return M
