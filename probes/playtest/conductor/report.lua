local files = require('files')
local multi = require('arcadePlaytest/multi')
local realSys = require('sys')
local M = {}
local Report = {}
Report.__index = Report

local function readAll(path)
  local f, err, code = io.open(path, 'rb')
  if not f and code == 2 then return nil end
  assert(f, err)
  local text = assert(f:read('*a'))
  assert(f:close())
  return text
end

local function startsWith(text, prefix) return text:sub(1, #prefix) == prefix end

function M.copyLog(src, dst, offset, marker)
  local text = readAll(src)
  if not text then return false end
  local start = 1
  if offset and offset <= #text then start = offset + 1 end
  if marker then
    local position, found = start, nil
    while position <= #text do
      local newline = text:find('\n', position, true) or #text + 1
      local line = text:sub(position, newline - 1)
      local at = line:find(marker, 1, true)
      if at and line:sub(at + #marker):match('^%s*$') then found = position; break end
      position = newline + 1
    end
    if found then
      start = found
    else
      text, start = 'log unavailable: launch marker not found\n', 1
    end
  end
  files.createNew(dst, text:sub(start))
  return true
end

function M.new(options)
  local self = setmetatable({}, Report)
  self.run = options.run
  self.dir, self.suite, self.commit = options.dir, options.suite, options.commit
  self.mode = options.mode or 'suite'
  self.roles = {}
  self.launches = {}
  self.observedOrder = {}
  self.observedCount = 0
  self.sys = options.sys or realSys
  if options.roles then self:setRoles(options.roles) end
  local ok, out = self.sys.run({'mkdir', '-p', '-m', '700', '--', self.dir})
  assert(ok, out)
  return self
end

function Report:observeRecord(record)
  self.observedCount = self.observedCount + 1
  self.observedOrder[record] = self.observedCount
end

function Report:setRoles(list)
  self.roles = {}
  for _, role in ipairs(list) do self.roles[#self.roles + 1] = role.role or role end
end

function Report:setCommit(commit) self.commit = commit end
function Report:fps(value) self.frames = value end
function Report:setFailure(reason) self.failure = self.failure or reason end
function Report:addNote(text)
  self.notes = self.notes or {}
  self.notes[#self.notes + 1] = text
end
function Report:addProblem(text)
  self.extraProblems = self.extraProblems or {}
  self.extraProblems[#self.extraProblems + 1] = text
end
function Report:setInterrupted() self.interrupted = true end
function Report:setGame(value) self.game = value end

local function copyDirectoryLogs(self, role, launch, logsDir)
  local target = self.dir .. '/logs/' .. role .. '-' .. launch
  local ok, out = self.sys.run({'mkdir', '-p', '-m', '700', '--', target})
  assert(ok, out)
  for _, name in ipairs({'beamng.log', 'Launcher.log'}) do
    local ok, err = pcall(M.copyLog, logsDir .. '/' .. name, target .. '/' .. name)
    if not ok then self:addNote('could not copy ' .. name .. ' of ' .. launch .. ': ' .. tostring(err)) end
  end
end

function Report:addLaunch(role, launch, records, outcome, meta, logsDir, verified)
  local copy = {}
  for i, record in ipairs(records or {}) do
    record.role = role
    copy[i] = record
  end
  local item = {role = role, launch = launch, records = copy, outcome = outcome, meta = meta, verified = verified}
  local replaced = false
  for i, existing in ipairs(self.launches) do
    if existing.launch == launch and existing.role == role then
      self.launches[i], replaced = item, true
      break
    end
  end
  if not replaced then self.launches[#self.launches + 1] = item end
  local known = false
  for _, name in ipairs(self.roles) do if name == role then known = true end end
  if not known then self.roles[#self.roles + 1] = role end
  if logsDir then copyDirectoryLogs(self, role, launch, logsDir) end
end

local function launchesOf(self, role)
  local list = {}
  for _, item in ipairs(self.launches) do if item.role == role then list[#list + 1] = item end end
  return list
end

function Report:verdict()
  local problems = {}
  if self.interrupted then problems[#problems + 1] = 'the run was interrupted' end
  if self.failure then problems[#problems + 1] = self.failure end
  for _, text in ipairs(self.extraProblems or {}) do problems[#problems + 1] = text end
  if self.mode == 'sign-in' then return #problems == 0, problems end
  if self.game or self.mode == 'game' then
    local game = self.game or {}
    if not game.joined then
      problems[#problems + 1] = 'the client has not joined (last phase ' .. tostring(game.phase) .. ')'
    elseif not game.matched then
      problems[#problems + 1] = 'the MCP server did not answer with this launch (last phase ' .. tostring(game.phase) .. ')'
    end
    return #problems == 0, problems
  end
  local required, records = {}, {}
  for _, role in ipairs(self.roles) do
    local list = launchesOf(self, role)
    if #list == 0 then problems[#problems + 1] = role .. ': never started' end
    for i, item in ipairs(list) do
      local latest = i == #list
      local outcome = item.outcome
      if latest then
        if outcome ~= 'completed' then
          problems[#problems + 1] = role .. ': latest launch ' .. item.launch .. ' ended ' .. tostring(outcome or 'without an outcome')
        elseif not item.meta then
          problems[#problems + 1] = role .. ': no published metadata for ' .. item.launch
        end
      elseif outcome ~= 'completed' and outcome ~= 'restarted' then
        problems[#problems + 1] = role .. ': earlier launch ' .. item.launch .. ' ended ' .. tostring(outcome or 'without an outcome')
      end
      if not self.interrupted and item.verified ~= true and (#item.records > 0 or (latest and outcome == 'completed')) then
        problems[#problems + 1] = role .. ': launch ' .. item.launch .. ' never verified its launcher (second port)'
      end
      for _, record in ipairs(item.records) do
        records[#records + 1] = record
        if record.kind == 'fail' then
          problems[#problems + 1] = role .. ': FAIL ' .. tostring(record.name)
        end
      end
      for name, names in pairs(item.meta and item.meta.required or {}) do
        required[name] = required[name] or {}
        for _, check in ipairs(names) do required[name][check] = true end
      end
    end
  end
  local merged = {}
  for name, set in pairs(required) do
    merged[name] = {}
    for check in pairs(set) do merged[name][#merged[name] + 1] = check end
  end
  for _, missing in ipairs(multi.missingRequired({required = merged}, records)) do
    problems[#problems + 1] = 'required check without a PASS or FAIL: ' .. missing
  end
  return #problems == 0, problems
end

function Report:exitCode()
  local ok, problems = self:verdict()
  return ok and 0 or 1, problems
end

local function isDirectory(self, path)
  local ok, out = self.sys.run({'find', path, '-maxdepth', '0', '-type', 'd', '-print'})
  return ok and out ~= ''
end

local function isFile(self, path)
  local ok, out = self.sys.run({'find', path, '-maxdepth', '0', '-type', 'f', '-print'})
  return ok and out ~= ''
end

local function resolve(self, path)
  local ok, out = self.sys.run({'realpath', '-e', '--', path})
  if ok then return (out:match('^([^\n]*)')) end
end

function Report:collectShots(clientRoot, run, role, identity)
  if not isDirectory(self, self.dir) then return nil, 'the report folder is not a real directory' end
  if type(identity) ~= 'string' then return nil, 'no recorded capture folder for ' .. tostring(role or run) end
  local found, why = files.captureId(clientRoot, run)
  if found ~= identity then
    return nil, found and 'the capture folder is not the directory created for this run' or tostring(why)
  end
  local shots = self.dir .. '/shots'
  local present, listing = self.sys.run({'find', shots, '-maxdepth', '0', '-print'})
  if present and listing ~= '' then
    if not isDirectory(self, shots) then return nil, 'the shots folder is not a real directory' end
  else
    local ok, out = self.sys.run({'mkdir', '-m', '700', '--', shots})
    if not ok then return nil, out end
  end
  local prefix = 'screenshots/arcade-playtest/' .. run .. '/'
  local capture = resolve(self, clientRoot .. '/' .. prefix:sub(1, -2))
  local rootReal = resolve(self, clientRoot)
  if capture then
    if not rootReal or not startsWith(capture, rootReal .. '/') then
      return nil, 'the capture folder resolves outside the client root'
    end
  end
  local moved = 0
  for _, item in ipairs(self.launches) do
    if not role or item.role == role then
      local index = 0
      for _, record in ipairs(item.records) do
        if record.kind == 'look' then
          index = index + 1
          local name = type(record.shot) == 'string' and record.shot:sub(#prefix + 1)
          local safe = name and startsWith(record.shot, prefix) and name:match('^[A-Za-z0-9._-]+$') and name ~= '.' and name ~= '..'
          local source = safe and capture and clientRoot .. '/' .. record.shot
          local real = source and isFile(self, source) and resolve(self, source)
          if real and startsWith(real, capture .. '/') then
            local destination = item.role .. '-' .. item.launch .. '-' .. index .. '.png'
            local f = assert(io.open(real, 'rb'))
            local data = assert(f:read('*a'))
            assert(f:close())
            files.writeAtomic(shots .. '/' .. destination, data)
            assert(os.remove(real))
            record.shotFile, record.shotNote = 'shots/' .. destination, nil
            moved = moved + 1
          elseif not record.shotFile then
            record.shotNote = 'no screenshot'
          end
        end
      end
    end
  end
  pcall(files.removeCapture, clientRoot, run, identity)
  return moved
end

local function stamp(at)
  at = tonumber(at) or 0
  local millis = math.floor(at * 1000 + 0.5)
  return os.date('%H:%M:%S', math.floor(millis / 1000)) .. string.format('.%03d', millis % 1000)
end

local function describe(record)
  local text = tostring(record.kind):upper() .. ' ' .. tostring(record.name or '')
  if record.detail ~= nil and record.detail ~= '' then text = text .. ': ' .. tostring(record.detail) end
  return text
end

local function counts(records)
  local result = {pass = 0, fail = 0, skip = 0, look = 0}
  for _, record in ipairs(records) do
    if result[record.kind] then result[record.kind] = result[record.kind] + 1 end
  end
  return result
end

local function summary(c)
  return ('%d PASS, %d FAIL, %d SKIP, %d LOOK'):format(c.pass, c.fail, c.skip, c.look)
end

function Report:render()
  local ok, problems = self:verdict()
  local lines = {}
  local function add(text) lines[#lines + 1] = text end
  if self.run then add('Run: ' .. self.run) end
  add('Playtest report: ' .. tostring(self.suite or self.mode or 'game'))
  add('Commit: ' .. tostring(self.commit or 'unknown'))
  add('Frame rate (own client): ' .. (self.frames and string.format('%.1f fps', self.frames) or 'not measured'))
  add('Result: ' .. (self.interrupted and not self.run and 'interrupted' or ok and 'PASS' or 'FAIL'))
  if #problems > 0 then
    add('Problems:')
    for _, problem in ipairs(problems) do add('  - ' .. problem) end
  end
  if self.notes and #self.notes > 0 then
    add('Notes:')
    for _, note in ipairs(self.notes) do add('  - ' .. note) end
  end
  add('')
  add('Launches:')
  for _, role in ipairs(self.roles) do
    for _, item in ipairs(launchesOf(self, role)) do
      add(('  [%s/%s] %s'):format(role, item.launch, item.outcome or (self.interrupted and 'interrupted' or 'no outcome')))
    end
  end
  add('')
  add('Lines:')
  local all, order = {}, 0
  for _, item in ipairs(self.launches) do
    for _, record in ipairs(item.records) do
      order = order + 1
      all[#all + 1] = {record = record, item = item, order = order}
    end
  end
  table.sort(all, function(a, b)
    local x, y = tonumber(a.record.at) or 0, tonumber(b.record.at) or 0
    if x ~= y then return x < y end
    local seenA, seenB = self.observedOrder[a.record], self.observedOrder[b.record]
    if seenA ~= seenB then return (seenA or math.huge) < (seenB or math.huge) end
    return a.order < b.order
  end)
  for _, entry in ipairs(all) do
    add(('%s [%s/%s] %s'):format(stamp(entry.record.at), entry.item.role, entry.item.launch, describe(entry.record)))
  end
  add('')
  add('Summary:')
  local overall = {}
  for _, role in ipairs(self.roles) do
    local records = {}
    for _, item in ipairs(launchesOf(self, role)) do
      for _, record in ipairs(item.records) do
        records[#records + 1] = record
        overall[#overall + 1] = record
      end
    end
    add('  ' .. role .. ': ' .. summary(counts(records)))
  end
  add('  overall: ' .. summary(counts(overall)))
  add('')
  add('For the maintainer to skim:')
  local any = false
  for _, entry in ipairs(all) do
    if entry.record.kind == 'look' then
      any = true
      add(('  [%s/%s] %s: %s (%s) - not reviewed'):format(entry.item.role, entry.item.launch, tostring(entry.record.name),
        tostring(entry.record.detail or ''), entry.record.shotFile or entry.record.shotNote or 'no screenshot'))
    end
  end
  if not any then add('  nothing to look at') end
  return table.concat(lines, '\n') .. '\n'
end

function Report:write(path, writer)
  path = path or self.dir .. '/report.txt'
  local save = writer or files.writeAtomic
  save(path, self:render())
  return path
end

return M
