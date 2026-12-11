local source = debug.getinfo(1, 'S').source
local here = source:match('^@(.*)/[^/]*$') or '.'
for _, entry in ipairs({here .. '/?.lua', here .. '/../client/lua/ge/extensions/?.lua'}) do
  if not package.path:find(entry, 1, true) then package.path = entry .. ';' .. package.path end
end

local ffi = require('ffi')
local bit = require('bit')
local realSys = require('sys')
local realFiles = require('files')
local realState = require('state')
local realRoles = require('roles')
local realOwnership = require('ownership')
local realClientctl = require('clientctl')
local realReport = require('report')
local json = require('json')

ffi.cdef[[
int flock(int fd, int operation);
]]

local M, C = {}, ffi.C
local EWOULDBLOCK = 11
local MCP_URL = 'http://127.0.0.1:29292/mcp'
local IDENTITY_CODE = 'return arcadePlaytestKit.identity().launch'
local STARTUP_SECONDS, STAGE_SECONDS, TAIL_SECONDS = 900, 900, 600
local SERVER_WAIT_SECONDS, PRIMARY_PORT = 60, 4450
local FOREIGN_SAMPLE_SECONDS = 125
local TICK_SECONDS = 0.5
local jobLimits = {prepare = 120, start = 180, ['primary-start'] = 180, ['own-start'] = 290, stop = 120, ['own-stop'] = 120}

function M.lock(path)
  local fd = C.open(path, bit.bor(2, 0x40, 0x80000), ffi.new('unsigned int', 384))
  if fd < 0 then error(path .. ': ' .. ffi.string(C.strerror(ffi.errno())), 2) end
  if C.flock(fd, bit.bor(2, 4)) < 0 then
    local err = ffi.errno()
    C.close(fd)
    if err == EWOULDBLOCK then return nil end
    error(path .. ': ' .. ffi.string(C.strerror(err)), 2)
  end
  return {fd = fd}
end

function M.unlock(handle) C.close(handle.fd) end

local function readAll(path)
  local f, err, code = io.open(path, 'rb')
  if not f and code == 2 then return nil end
  assert(f, err)
  local text = assert(f:read('*a'))
  assert(f:close())
  return text
end

local function exists(path)
  local f = io.open(path, 'rb')
  if f then f:close() end
  return f ~= nil
end

local function startsWith(text, prefix) return text:sub(1, #prefix) == prefix end

local function tail(text, limit)
  text = text:gsub('%s+$', '')
  if #text > limit then return '...' .. text:sub(-limit) end
  return text
end

local valueOptions = {['--run'] = 'run', ['--suite'] = 'suite', ['--checkout'] = 'checkout', ['--keep'] = 'keep',
  ['--report'] = 'report', ['--server-port'] = 'serverPort', ['--server-unit'] = 'serverUnit',
  ['--server-log'] = 'serverLog', ['--stage'] = 'stage', ['--sha'] = 'sha'}

local function parse(argv)
  local mode = argv[1]
  if mode == '--recover' then
    if #argv ~= 2 then return nil, 'usage: main.lua --recover <run>' end
    return {mode = 'recover', run = argv[2]}
  end
  if mode ~= 'suite' and mode ~= 'game' and mode ~= 'sign-in' then
    return nil, 'usage: main.lua suite|game|sign-in|--recover ...'
  end
  local a = {mode = mode, stageArgs = {}}
  local seen = {}
  local i = 2
  while i <= #argv do
    local name, value = argv[i], argv[i + 1]
    if name == '--managed-server' then
      if a.managedServer then return nil, name .. ': given twice' end
      a.managedServer = true
      i = i + 1
    elseif value == nil then
      return nil, name .. ': missing value'
    elseif name == '--stage-arg' then
      a.stageArgs[#a.stageArgs + 1] = value
      i = i + 2
    elseif valueOptions[name] then
      if seen[name] then return nil, name .. ': given twice' end
      seen[name] = true
      a[valueOptions[name]] = value
      i = i + 2
    else
      return nil, 'unknown option: ' .. name
    end
  end
  return a
end

local function serverUnit(run) return 'arcade-' .. run .. '-server.service' end
local function conductorUnit(run) return 'arcade-playtest-' .. run .. '.service' end

local function validServerClaim(claim, run)
  return type(claim) == 'table' and claim.type == 'server'
    and claim.name == serverUnit(run) and claim.conductor == conductorUnit(run)
    and type(claim.owner) == 'string' and #claim.owner == 24 and claim.owner:match('^[0-9a-f]+$')
end

local function resolvePath(sys, path)
  local ok, out = sys.run({'realpath', '-m', '--', path})
  if ok then return (out:match('^([^\n]*)')) end
end

local function validate(a, sys)
  local function check(condition, message) if not condition then return message end end
  for name, value in pairs(a) do
    if type(value) == 'string' and value:find('$(', 1, true) then return name .. ': contains $(' end
  end
  for _, value in ipairs(a.stageArgs) do
    if value:find('$(', 1, true) then return '--stage-arg: contains $(' end
  end
  local bad = check(a.run and a.run:match('^[A-Za-z0-9_-]+$'), 'invalid run name')
    or check(a.checkout and a.checkout:sub(1, 1) == '/' and sys.run({'test', '-d', a.checkout}), 'checkout is not an existing directory')
  if bad then return bad end
  if a.managedServer then
    if a.mode ~= 'suite' then return '--managed-server is valid only for suite' end
    local name = serverUnit(a.run)
    if #name > 255 or #conductorUnit(a.run) > 255 or (a.serverUnit and a.serverUnit ~= name) then
      return 'invalid managed server unit'
    end
    a.serverUnit = name
  end
  local suiteOptions = a.suite or a.keep or a.report or a.stage or a.sha or #a.stageArgs > 0
  if a.mode == 'sign-in' then
    if suiteOptions or a.serverUnit or a.serverPort or a.serverLog then return 'sign-in accepts only a run name and checkout' end
    return
  end
  bad = check(a.serverUnit and a.serverUnit:match('^[A-Za-z0-9_.-]+$'), 'invalid server unit')
    or check(a.serverPort and a.serverPort:match('^%d+$') and tonumber(a.serverPort) >= 1 and tonumber(a.serverPort) <= 65535,
      'invalid server port')
    or check(a.serverLog, 'missing --server-log')
  if bad then return bad end
  local checkout = resolvePath(sys, a.checkout)
  local function inside(name, path)
    if not path or path:sub(1, 1) ~= '/' then return name .. ': expected an absolute path' end
    local resolved = resolvePath(sys, path)
    if not resolved or not startsWith(resolved, checkout .. '/') then return name .. ': outside the checkout' end
  end
  if a.mode == 'game' then
    if suiteOptions then
      return 'suite options are not valid in game mode'
    end
    return inside('--server-log', a.serverLog)
  end
  bad = check(a.suite and a.suite:match('^[A-Za-z0-9_]+$'), 'invalid suite name')
    or check(a.sha == nil or a.sha:match('^%x+$') and #a.sha == 40 and a.sha == a.sha:lower()
      or a.sha:match('^v[0-9][0-9A-Za-z.+-]*$'), 'invalid --sha')
  if bad then return bad end
  return inside('--stage', a.stage) or inside('--keep', a.keep) or inside('--report', a.report)
    or inside('--server-log', a.serverLog)
end

local function accountHome(sys)
  if os.getenv('ARCADE_TEST_MODE') == '1' then
    local home = os.getenv('ARCADE_PASSWD_HOME')
    if home and home ~= '' then return home end
  end
  local ok, uid = sys.run({'id', '-u'})
  assert(ok, uid)
  local found, account = sys.run({'getent', 'passwd', assert(uid:match('^(%d+)'))})
  assert(found, account)
  local home = assert(account:match('^[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(/[^:]*):'))
  return home
end

local function defaults()
  local sys = realSys
  local base = os.getenv('ARCADE_BASE')
  assert(base and base:sub(1, 1) == '/', 'ARCADE_BASE must be an absolute path')
  local home = accountHome(sys)
  local stateRoot
  if os.getenv('ARCADE_TEST_MODE') == '1' then stateRoot = os.getenv('ARCADE_PLAYTEST_STATE') end
  if not stateRoot or stateRoot == '' then stateRoot = home .. '/.local/state/arcade-playtest' end
  local own = os.getenv('ARCADE_OWN_USER')
  local clients = os.getenv('ARCADE_CLIENTS_HOME')
  return {sys = sys, files = realFiles, state = realState, roles = realRoles,
    ownership = realOwnership.new{sys = sys}, clientctl = realClientctl, report = realReport,
    base = base, lockPath = stateRoot .. '/lock', stateDir = stateRoot .. '/runs',
    ownRoot = (own and own ~= '') and own or home .. '/.local/share/BeamNG/BeamNG.drive/current',
    clientsHome = (clients and clients ~= '') and clients or home .. '/.local/share/BeamNG-arcade',
    ownLauncherLog = home .. '/.local/share/BeamMP-Launcher/Launcher.log',
    err = function(text) io.stderr:write(text, '\n') end,
    out = function(text) io.stdout:write(text, '\n') end}
end

local function matching(record, run, launch, invocation)
  return type(record) == 'table' and record.run == run and record.launch == launch
    and (invocation == nil or record.invocation == invocation)
end

local function timeoutSeconds(value)
  if type(value) == 'number' and value == value and value >= 0 and value < math.huge then return value end
end
M.timeoutSeconds = timeoutSeconds

local function readJsonObject(path)
  local text = readAll(path)
  if not text or text == '' then return nil end
  local value = json.decode(text)
  if type(value) == 'table' then return value end
end

local function readMeta(path)
  local text = readAll(path)
  if not text or text == '' then return nil end
  local value = json.decode(text)
  if type(value) == 'table' then return value end
  local fixed, count = text:gsub('("timeoutSum"%s*:%s*)[%-%+%d%.eE]+', '%1null')
  if count == 1 then
    value = json.decode(fixed)
    if type(value) == 'table' then return value end
  end
end

local function readLaunchFiles(deps, run, invocation, launch, directory, suite)
  local meta = readMeta(directory .. '/meta.json')
  if meta and not (meta.run == run and meta.launch == launch and meta.invocation == invocation) then meta = nil end
  local outcome = readJsonObject(directory .. '/outcome.json')
  if outcome and not (outcome.run == run and outcome.launch == launch and outcome.invocation == invocation
    and type(outcome.outcome) == 'string') then outcome = nil end
  local records, info = {}, {lines = {}, count = 0, present = false, reason = outcome and outcome.reason}
  local path = directory .. '/' .. suite .. '.lines.jsonl'
  if exists(path) then
    local all = deps.files.readJsonl(path, 0)
    info.present, info.count = true, #all
    for index, record in ipairs(all) do
      if matching(record, run, launch, invocation) then
        records[#records + 1] = record
        info.lines[index] = record
      end
    end
  end
  return records, meta, outcome and outcome.outcome, info
end

local function removeCreated(sys, path, run, launches)
  local directory, name = path:match('^(/.*)/([^/]+)$')
  if not directory or (name ~= 'join.json' and name ~= 'mailbox.json') then return nil, 'refused', 'unexpected path ' .. path end
  local ok, real = sys.run({'realpath', '-e', '--', directory})
  if not ok then
    if tostring(real):find('No such file or directory', 1, true) then return true end
    return nil, 'failed', 'cannot resolve ' .. directory .. ': ' .. tail(tostring(real), 200)
  end
  if (real:match('^([^\n]*)')) ~= directory then return nil, 'refused', directory .. ' goes through a symbolic link' end
  local plain, found = sys.run({'find', path, '-maxdepth', '0', '-type', 'f', '-links', '1', '-print'})
  if not (plain and found ~= '') then
    if not sys.run({'test', '-e', path}) and not sys.run({'test', '-L', path}) then return true end
    return nil, 'refused', path .. ' is not a plain single-link file'
  end
  local text = readAll(path)
  local value = text and text ~= '' and json.decode(text)
  if not (type(value) == 'table' and value.run == run
    and (value.launch == nil or launches == nil or launches[value.launch])) then
    return nil, 'foreign', path .. ' does not belong to this run'
  end
  local removed, err = os.remove(path)
  if removed then return true end
  return nil, 'failed', tostring(err)
end

local function unitAbsent(ok, text, code)
  return not ok and (code == 5 or tostring(text):find('not loaded', 1, true) ~= nil)
end

local function provisional(run)
  return 'Run: ' .. run .. '\nResult: FAIL\nFinalization incomplete\n'
end

local function reportClaim(info, run)
  if info.publication and type(info.report) == 'string' and type(info.reportIdentity) == 'string'
    and type(info.reportKey) == 'string' and #info.reportKey == 24 and info.reportKey:match('^[0-9a-f]+$') then
    return {dir = info.report, identity = info.reportIdentity, key = info.reportKey, run = run}
  end
end

local function publicationStatus(deps, claim)
  if claim then return deps.files.reportPublication(claim, provisional(claim.run)) end
end

local function needsPublication(status)
  return status == 'pending' or status == 'detached' or status == 'unlinked'
end

local function recoverPublication(deps, claim)
  local run = claim.run
  local failure = 'Run: ' .. run .. '\nResult: FAIL\nFinalization interrupted\n'
  deps.files.restoreReport(claim, provisional(run), failure)
end

local function recoverClientLogs(deps, rep, c, mode)
  local function copy(source, name, offset, marker)
    local destination = c.dir .. '/' .. name
    if exists(destination) then return end
    local ok, err = pcall(deps.report.copyLog, source, destination, offset, marker)
    if not ok then rep:addNote('could not recover ' .. name .. ' of ' .. c.launch .. ': ' .. tostring(err)) end
  end
  if mode ~= 'sign-in' then copy(c.root .. '/beamng.log', 'beamng.log', nil, 'launch ' .. c.launch)
  elseif c.gameStart then copy(c.root .. '/beamng.log', 'beamng.log') end
  if c.launcherLogOffset then copy(c.launcherLog, 'Launcher.log', c.launcherLogOffset) end
end

local function recoverOne(deps, run, out)
  local st = deps.state.open(deps.stateDir, run)
  if not st then return false end
  local sys = deps.sys
  local info, units, paths, launches, order = {}, {}, {}, {}, {}
  for _, record in ipairs(st:records()) do
    local value = record.value
    if record.kind == 'run' and type(value) == 'table' then
      for k, v in pairs(value) do info[k] = v end
    elseif record.kind == 'unit' then
      local part = type(value) == 'string' and value:match('^arcade%-playtest%-.+%-primary%-([a-z]+)%.service$')
      if part == 'launcher' or part == 'game' then
        out('recovery: left ' .. value .. ' in place: no primary ownership claim')
      elseif type(value) == 'string' and value:match('^arcade%-[A-Za-z0-9_-]+%-server%.service$') then
        out('recovery: left ' .. value .. ' in place: no managed server ownership claim')
      else
        units[#units + 1] = value
      end
    elseif record.kind == 'created' and type(value) == 'string' then
      paths[#paths + 1] = value
    elseif record.kind == 'client' and type(value) == 'table' and type(value.launch) == 'string' then
      local item = launches[value.launch]
      if not item then
        item = {launch = value.launch}
        launches[value.launch] = item
        order[#order + 1] = item
      end
      for k, v in pairs(value) do item[k] = v end
    end
  end
  local claim = reportClaim(info, run)
  if st:isFinished() then
    if needsPublication(publicationStatus(deps, claim)) then recoverPublication(deps, claim) end
    return false
  end
  local problems = {}
  local issued = {}
  for _, item in ipairs(order) do issued[item.launch] = true end
  for i = #units, 1, -1 do
    local unit = units[i]
    local argv, label
    if validServerClaim(unit, run) then
      local ok, detail = deps.ownership:stopServer(unit)
      if not ok then
        problems[#problems + 1] = 'could not stop ' .. unit.name .. ': ' .. tail(tostring(detail), 300)
      elseif detail == 'foreign' then
        out('recovery: left ' .. unit.name .. ' in place: it belongs to another service')
      end
    elseif type(unit) == 'string' then
      argv, label = {'systemctl', '--user', 'stop', '--', unit}, unit
    elseif type(unit) == 'table' and unit.type == 'primary' and type(unit.launch) == 'string'
      and unit.launch:match('^(.*)%-[a-z][a-z0-9_]*%-[1-9]%d*$') == run
      and type(unit.owner) == 'string' and #unit.owner == 24 and unit.owner:match('^[0-9a-f]+$')
      and (unit.part == 'game' or unit.part == 'launcher')
      and unit.name == 'arcade-playtest-' .. unit.launch .. '-primary-' .. unit.part .. '.service' then
      argv = {deps.base .. '/probes/playtest/clients', 'primary-stop', '--launch', unit.launch, '--owner', unit.owner,
        '--unit', unit.part}
      label = unit.name
    else
      problems[#problems + 1] = 'invalid unit record in ' .. run
    end
    if argv then
      local ok, text, code = sys.run(argv, 60)
      if not ok and not (type(unit) == 'string' and unitAbsent(ok, text, code)) then
        problems[#problems + 1] = 'could not stop ' .. label .. ': ' .. tail(tostring(text), 300)
      end
    end
  end
  for _, path in ipairs(paths) do
    local removed, kind, why = removeCreated(sys, path, run, issued)
    if not removed then
      out('recovery: left ' .. path .. ' in place: ' .. tostring(why))
      if kind == 'failed' then problems[#problems + 1] = 'could not remove ' .. path .. ': ' .. tostring(why) end
    end
  end
  local publication = publicationStatus(deps, claim)
  if info.publication and publication ~= 'pending' then
    if needsPublication(publication) then recoverPublication(deps, claim) end
    out('recovery: preserving the report destination for ' .. run)
  elseif not claim and (info.reported == true or (type(info.report) == 'string' and exists(info.report .. '/report.txt'))) then
    out('recovery: the report of ' .. run .. ' was written; leaving it as it is')
  elseif type(info.report) == 'string' and info.report:sub(1, 1) == '/' then
    local written, err = pcall(function()
      local rep = deps.report.new{dir = info.report, suite = info.suite, commit = info.commit, mode = info.mode,
        run = claim and run or nil}
      rep:setInterrupted()
      if claim then rep:setFailure('Finalization interrupted') end
      local roots, captures, latestPrimary = {}, {}, nil
      for _, item in ipairs(order) do
        if item.launcherLog and item.root and item.dir then latestPrimary = item end
      end
      if latestPrimary then recoverClientLogs(deps, rep, latestPrimary, info.mode) end
      for _, item in ipairs(order) do
        if item.role and item.root then
          local records, meta, outcome = {}, nil, nil
          if info.suite then
            local sources = {}
            if item.dir then sources[#sources + 1] = item.dir end
            sources[#sources + 1] = item.root .. '/settings/arcade-playtest'
            for _, directory in ipairs(sources) do
              local ok, a, b, c = pcall(readLaunchFiles, deps, run, run, item.launch, directory, info.suite)
              if ok and (#a > 0 or c) then records, meta, outcome = a, b, c; break end
            end
          end
          local final = item.outcome
          if final == 'ended' and outcome then final = outcome end
          rep:addLaunch(item.role, item.launch, records, final or outcome, meta, item.launcherLog and item.dir or nil, item.verified)
          roots[item.role] = item.root
          captures[item.role] = captures[item.role] or item.capture
        end
      end
      for role, root in pairs(roots) do pcall(rep.collectShots, rep, root, run, role, captures[role]) end
      if claim then
        deps.files.restoreReport(claim, provisional(run), rep:render())
      else
        rep:write(nil, function(path, text) deps.files.writeAtomic(path, text, true) end)
      end
    end)
    if not written then problems[#problems + 1] = 'could not write the interrupted report: ' .. tostring(err) end
  end
  if #problems > 0 then
    for _, problem in ipairs(problems) do out('recovery of ' .. run .. ': ' .. problem) end
    return nil, table.concat(problems, '; ')
  end
  st:finish()
  out('recovered interrupted run ' .. run)
  return true
end

local function recover(runName, deps, out)
  if not runName:match('^[A-Za-z0-9_-]+$') then out('invalid run name'); return 1 end
  deps.sys.run({'mkdir', '-p', '-m', '700', '--', (deps.lockPath:match('^(.*)/[^/]*$'))})
  local handle = (deps.lock or M.lock)(deps.lockPath)
  if not handle then
    out('Another playtest run holds the lock; it recovers interrupted runs when it starts.')
    return 0
  end
  local ok, done, why = pcall(recoverOne, deps, runName, out)
  M.unlock(handle)
  if not ok then out('recovery failed: ' .. tostring(done)); return 1 end
  if done == nil then out('recovery incomplete: ' .. tostring(why)); return 1 end
  return 0
end

local function newContext(a, deps, journal, out)
  local reportDir = a.mode == 'suite' and a.report or a.checkout .. '/.playtest/' .. a.run
  return {a = a, deps = deps, sys = deps.sys, journal = journal, out = out, mode = a.mode, suite = a.suite,
    invocation = a.mode == 'suite' and a.run or nil, reportDir = reportDir, launches = {}, order = {}, created = {}, problems = {},
    jobSeen = setmetatable({}, {__mode = 'k'}), jobKilled = setmetatable({}, {__mode = 'k'}),
    pendingSeen = setmetatable({}, {__mode = 'k'}), clientsBin = deps.base .. '/probes/playtest/clients',
    installer = deps.base .. '/probes/playtest/install.sh', startMono = deps.sys.mono(), nextProbe = 0}
end

local function addProblem(ctx, text)
  ctx.problems[#ctx.problems + 1] = text
  if ctx.rep then ctx.rep:addProblem(text) end
  ctx.out(text)
end

local function stopManagedServer(ctx)
  local claim = ctx.serverClaim
  if not claim then return end
  local ok, detail = ctx.deps.ownership:stopServer(claim)
  if not ok then
    ctx.incomplete = true
    addProblem(ctx, 'could not stop ' .. claim.name .. ': ' .. tail(tostring(detail), 300))
  elseif detail == 'foreign' then
    ctx.out('left ' .. claim.name .. ' in place: it belongs to another service')
  end
end

local function showReport(ctx)
  local ok, location = pcall(ctx.deps.files.reportLocation, ctx.claim)
  if ok and location then
    local label = location == 'report.txt' and 'Report: ' or 'Retained report: '
    ctx.out(label .. ctx.reportDir .. '/' .. location)
  end
end

local function finalizeReport(ctx)
  local function failed(message)
    addProblem(ctx, message)
    return ctx.rep:exitCode()
  end
  local initial = provisional(ctx.a.run)
  local candidate, bytes = 'report.candidate'
  local staged, err = pcall(ctx.rep.write, ctx.rep, candidate, function(_, text)
    ctx.deps.files.stageReport(ctx.claim, candidate, text)
    bytes = text
  end)
  if not staged then return failed('could not write the report: ' .. tostring(err)) end
  local verdict, problems = ctx.rep:exitCode()
  if ctx.incomplete then
    assert(verdict ~= 0, 'pending cleanup must fail the run')
  else
    local journal = ctx.journal
    local marked, why = pcall(journal.record, journal, 'run', {reported = true, candidate = candidate, verdict = verdict})
    if not marked then return failed('could not record that the report was written: ' .. tostring(why)) end
    local finished, finishError = pcall(journal.finish, journal)
    if not finished then return failed('could not finish the journal: ' .. tostring(finishError)) end
  end
  local published, why = pcall(ctx.deps.files.publishReport, ctx.claim, initial, bytes)
  if not published then return failed('could not publish the report: ' .. tostring(why)) end
  return verdict, problems
end

local function finishEarly(ctx, reason)
  ctx.out('Playtest run failed: ' .. reason)
  stopManagedServer(ctx)
  if ctx.rep then
    ctx.rep:setFailure(reason)
    finalizeReport(ctx)
    showReport(ctx)
  else
    pcall(ctx.journal.finish, ctx.journal)
  end
  return 1
end

local function recordCreated(ctx)
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    if c and c.launch and c.prepared == true then
      for _, name in ipairs({'join.json', 'mailbox.json'}) do
        local path = c.protocol .. '/' .. name
        ctx.created[path] = true
      end
    end
  end
end

local function printLine(ctx, role, launch, record)
  if record.kind == 'summary' then return end
  local text = tostring(record.kind):upper() .. ' ' .. tostring(record.name or '')
  if record.detail ~= nil and record.detail ~= '' then text = text .. ': ' .. tostring(record.detail) end
  ctx.out(('[%s/%s] %s'):format(role, launch, text))
end

local function afterDeadline(ctx)
  if ctx.frozen == true then return true end
  return ctx.deadline ~= nil and ctx.sys.mono() >= ctx.deadline
end

local function observe(ctx)
  local ctl = ctx.ctl
  recordCreated(ctx)
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    if c and c.launch then
      local item = ctx.launches[c.launch]
      if not item then
        item = {role = role.role, launch = c.launch, cursor = 0, lines = {}}
        ctx.launches[c.launch] = item
      end
      if c.status and c.status.phase ~= item.phase then
        item.phase = c.status.phase
        local prompt = item.phase == 'firstDrive' or item.phase == 'consent'
        local detail = prompt and type(c.status.detail) == 'string' and (': ' .. c.status.detail) or ''
        ctx.out(('[%s] %s%s'):format(role.role, tostring(item.phase), detail))
      end
      if ctx.suite then
        local meta = readMeta(c.protocol .. '/meta.json')
        if meta and meta.run == ctx.a.run and meta.launch == c.launch and meta.invocation == ctx.invocation then
          local encoded = json.encode(meta)
          if item.metaEncoded ~= encoded then
            if afterDeadline(ctx) then item.lateMeta = true else item.meta, item.metaEncoded = meta, encoded end
          end
        end
        local outcome = readJsonObject(c.protocol .. '/outcome.json')
        if outcome and outcome.run == ctx.a.run and outcome.launch == c.launch and outcome.invocation == ctx.invocation
          and type(outcome.outcome) == 'string'
          and (item.outcome ~= outcome.outcome or item.outcomeReason ~= outcome.reason) then
          if afterDeadline(ctx) then
            item.lateOutcome = outcome.outcome
          else
            item.outcome, item.outcomeReason = outcome.outcome, outcome.reason
            if not (c.pending and c.pending.restart and c.pending.stopIssued) then c.terminal = c.terminal or outcome end
            if outcome.outcome == 'stopped' and outcome.reason ~= 'unloaded' then item.failedStop = true end
          end
        end
        local path = c.protocol .. '/' .. ctx.suite .. '.lines.jsonl'
        if c.prepared == true and exists(path) then
          local records, cursor = ctx.deps.files.readJsonl(path, item.cursor)
          local first = item.cursor
          item.cursor = cursor
          local late
          for index, record in ipairs(records) do
            if matching(record, ctx.a.run, c.launch, ctx.invocation) then
              if late == nil then late = afterDeadline(ctx) end
              if late then
                item.lateLines = (item.lateLines or 0) + 1
              else
                item.lines[first + index] = record
                ctx.rep:observeRecord(record)
                printLine(ctx, role.role, c.launch, record)
              end
            end
          end
        end
      end
    end
  end
end

local function guard(ctx, mono)
  local ctl = ctx.ctl
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    local job = c and c.job
    if job then
      local first = job.startedMono or ctx.jobSeen[job]
      if not first then
        ctx.jobSeen[job] = mono
      elseif mono - first > (jobLimits[job.command] or 180) and not ctx.jobKilled[job] then
        ctx.jobKilled[job] = true
        ctx.sys.run({'kill', '-s', 'KILL', '--', '-' .. tostring(job.pid)}, 10)
      end
    end
    local pending = c and c.pending
    if pending then
      local first = ctx.pendingSeen[pending]
      if not first then
        ctx.pendingSeen[pending] = mono
      elseif pending.kind == 'leave' and mono - first >= 60 then
        ctl.requests[pending.id] = {state = 'failed', error = 'request timed out'}
        c.pending, c.leaveNow = nil, false
      elseif pending.kind ~= 'leave' and mono - first >= 300 then
        ctl.requests[pending.id] = {state = 'failed', error = 'request timed out'}
        c.pending = nil
        ctl.failed = ctl.failed or (role.role .. ': request timed out')
        ctl.over = true
      end
    end
  end
end

local function updateDeadline(ctx, mono)
  if ctx.budgetSet then return end
  local largest, published = 0, false
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    local item = c and c.launch and ctx.launches[c.launch]
    local part = c and c.status and c.status.part
    local started = (item and item.meta) or part == 'running' or part == 'done'
    if started then
      if not (item and item.meta) then return end
      published = true
      local sum = timeoutSeconds(item.meta.timeoutSum)
      if sum == nil and not item.sumNoted then
        item.sumNoted = true
        ctx.rep:addNote(role.role .. ': the published timeout sum of ' .. item.launch .. ' is not a finite number of seconds; ignored')
      end
      if sum and sum > largest then largest = sum end
    end
  end
  if not published then return end
  ctx.budgetSet = true
  ctx.deadline = mono + largest + TAIL_SECONDS
end

local function recordFrames(ctx)
  for _, role in ipairs(ctx.roles) do
    if not ctx.ctl:joined(role.role) then return end
  end
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    local fps = role.kind == 'own' and c.status and c.status.fps
    if type(fps) == 'number' and fps > 0 then ctx.fps = fps end
  end
end

local function probeIdentity(ctx, launch)
  local body = json.encode({jsonrpc = '2.0', id = 1, method = 'tools/call',
    params = {name = 'run_lua', arguments = {code = IDENTITY_CODE}}})
  local ok, text = ctx.sys.run({'curl', '--silent', '--max-time', '5', '-X', 'POST', '-H', 'Content-Type: application/json',
    '--data', body, MCP_URL}, 10)
  if not ok then return false end
  local answer = json.decode(text)
  local result = type(answer) == 'table' and answer.result
  local content = type(result) == 'table' and result.content
  local first = type(content) == 'table' and content[1]
  return type(first) == 'table' and result.isError ~= true and first.text == launch
end

local function finished(ctx, mono)
  local ctl = ctx.ctl
  if ctx.mode == 'sign-in' then
    return ctl.clients[ctx.ownRole.role].signInClosed == true
  end
  if ctx.mode == 'game' then
    local c = ctl.clients[ctx.roles[1].role]
    if not (c and c.launch and c.verified == true and ctl:joined(ctx.roles[1].role)) then return false end
    if mono >= ctx.nextProbe then
      ctx.nextProbe = mono + 2
      ctx.matched = probeIdentity(ctx, c.launch)
    end
    return ctx.matched == true
  end
  local done = true
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    local item = c and c.launch and ctx.launches[c.launch]
    if not item or c.pending or not (item.outcome == 'completed' or item.outcome == 'stopped') then
      done = false
    elseif item.outcome == 'completed' then
      local foreign, unverified = (c.badSamples or 0) > 0, c.verified ~= true
      if item.foreignFrom and c.clearedAt and c.clearedAt >= item.foreignFrom + FOREIGN_SAMPLE_SECONDS then foreign = true end
      item.foreignFrom = foreign and (item.foreignFrom or mono) or nil
      item.unverifiedFrom = unverified and (item.unverifiedFrom or mono) or nil
      if foreign or unverified then
        local gone = c.alive == false
        local port = (c.port or 4444 + 2 * (role.slot or 0)) + 1
        if foreign and (gone or mono - item.foreignFrom >= FOREIGN_SAMPLE_SECONDS) then
          ctl.failed = ctl.failed or (role.role .. ': second port ownership failed on port ' .. port)
          ctl.over = true
          return false
        end
        if unverified and mono - (c.joinedAt or item.unverifiedFrom) >= realClientctl.SECOND_PORT_WAIT_SECONDS then
          ctl.failed = ctl.failed or (role.role .. ': second port connection timed out on port ' .. port)
          ctl.over = true
          return false
        end
        if not gone then done = false end
      end
    end
  end
  return done
end

local function ownershipTail(ctx, mono)
  if ctx.mode ~= 'suite' then return end
  local attempts, deadline = {}, ctx.deadline
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    local item = c and c.launch and ctx.launches[c.launch]
    if not item or c.pending or c.job or not (item.outcome == 'completed' or item.outcome == 'stopped') then return end
    local completed = item.outcome == 'completed'
    if completed and c.verified ~= true then
      if c.alive ~= true or not c.joinedAt or c.joinedAt >= ctx.deadline then return end
      deadline = math.max(deadline, c.joinedAt + realClientctl.SECOND_PORT_WAIT_SECONDS)
    end
    attempts[role.role] = {launch = c.launch, attempt = c.attempt, completed = completed}
  end
  if deadline > ctx.deadline and deadline > mono then return attempts, deadline end
end

local function sameOwnershipAttempts(ctx, attempts)
  for _, role in ipairs(ctx.roles) do
    local c, saved = ctx.ctl.clients[role.role], attempts[role.role]
    local outcome = saved.completed and 'completed' or 'stopped'
    if not c or c.pending or c.job or c.launch ~= saved.launch or c.attempt ~= saved.attempt
      or ctx.launches[saved.launch].outcome ~= outcome then return false end
  end
  return true
end

local function safeTick(ctx)
  if ctx.tickBroken then return false end
  local ok, result, reason = pcall(ctx.ctl.tick, ctx.ctl, ctx.sys.now())
  if not ok then
    ctx.tickBroken = true
    ctx.out('conductor error: ' .. tostring(result))
    ctx.tickError = ctx.tickError or ('conductor error: ' .. tostring(result))
    return false
  end
  if result == false and reason ~= ctx.knownFailure then
    ctx.out('conductor error: ' .. tostring(reason))
    ctx.tickError = ctx.tickError or ('conductor error: ' .. tostring(reason))
  end
  return true
end

local function loop(ctx)
  local sys = ctx.sys
  local attempts, ownershipDeadline, pastAttempts, pastOwnershipDeadline
  while true do
    local mono = sys.mono()
    if not attempts and mono < ctx.deadline then
      local ok, err = pcall(function()
        observe(ctx)
        guard(ctx, mono)
        updateDeadline(ctx, mono)
        recordFrames(ctx)
      end)
      if not ok then return false, 'cannot read client files: ' .. tostring(err) end
      mono = sys.mono()
    end
    if ctx.ctl.failed then return false, ctx.ctl.failed end
    if not attempts and mono >= ctx.deadline then
      ctx.frozen = true
      attempts, ownershipDeadline = ownershipTail(ctx, mono)
      if not attempts and pastAttempts and mono < pastOwnershipDeadline and sameOwnershipAttempts(ctx, pastAttempts) then
        attempts, ownershipDeadline = pastAttempts, pastOwnershipDeadline
      end
      if not attempts then return false, 'deadline exceeded' end
      ctx.ownershipWait = true
    end
    local checked, complete = pcall(finished, ctx, mono)
    if not checked then return false, 'conductor error: ' .. tostring(complete) end
    if ctx.ctl.failed then return false, ctx.ctl.failed end
    if complete then
      if sys.mono() >= (ownershipDeadline or ctx.deadline) then
        ctx.frozen = true
        return false, 'deadline exceeded'
      end
      return true
    end
    if ownershipDeadline and mono >= ownershipDeadline then return false, 'deadline exceeded' end
    if not attempts then pastAttempts, pastOwnershipDeadline = ownershipTail(ctx, mono) end
    local ticked, running, reason = pcall(ctx.ctl.tick, ctx.ctl, sys.now(), attempts)
    if not ticked then return false, 'conductor error: ' .. tostring(running) end
    if ctx.ctl.failed then return false, ctx.ctl.failed end
    if attempts and not running then return false, reason end
    local wait = ownershipDeadline and math.min(TICK_SECONDS, ownershipDeadline - sys.mono()) or TICK_SECONDS
    if wait > 0 then sys.sleep(wait) end
  end
end

local function settle(ctx, seconds, condition)
  local sys = ctx.sys
  local started = sys.mono()
  while sys.mono() - started < seconds do
    pcall(function() observe(ctx); guard(ctx, sys.mono()) end)
    if not condition() then return true end
    if not safeTick(ctx) then return false end
    sys.sleep(TICK_SECONDS)
  end
  return false
end

local function anyJob(ctx)
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    if c and c.job then return true end
  end
  return false
end

local function allOutcomes(ctx)
  for _, role in ipairs(ctx.roles) do
    local c = ctx.ctl.clients[role.role]
    local item = c and c.launch and ctx.launches[c.launch]
    if c and c.launch and not (item and (item.outcome or item.lateOutcome)) then return false end
  end
  return true
end

local function collectLogs(ctx, c)
  local deps = ctx.deps
  local own = c.spec.kind == 'own'
  ctx.sys.run({'mkdir', '-p', '-m', '700', '--', c.dir})
  local ok, err = pcall(function()
    local signIn = ctx.mode == 'sign-in'
    if not signIn or c.gameStart then
      local marker = not signIn and own and 'launch ' .. c.launch or nil
      ctx.deps.report.copyLog(c.root .. '/beamng.log', c.dir .. '/beamng.log', nil, marker)
    end
    local launcher = c.launcherLog or (own and deps.ownLauncherLog or deps.clientsHome .. '/' .. c.spec.name .. '/launcher/Launcher.log')
    ctx.deps.report.copyLog(launcher, c.dir .. '/Launcher.log', own and c.launcherOffset or nil)
  end)
  if not ok then ctx.out('could not collect logs for ' .. c.launch .. ': ' .. tostring(err)) end
end

local function lateNote(ctx, role, item, lines)
  local parts = {}
  if item.lateMeta then parts[#parts + 1] = 'metadata' end
  if item.lateOutcome then parts[#parts + 1] = 'an outcome' end
  local count = math.max(item.lateLines or 0, lines or 0)
  if count > 0 then parts[#parts + 1] = count .. ' line(s)' end
  if #parts > 0 then
    ctx.rep:addNote(role .. ': ' .. table.concat(parts, ', ') .. ' of ' .. item.launch
      .. ' first appeared after the deadline and are not counted')
  end
end

local function launchResult(ctx, role, launch, directory, current)
  local item = ctx.launches[launch]
  if current and ctx.frozen and not ctx.ownershipWait and item then
    local lines = {}
    for index, record in pairs(item.lines) do lines[#lines + 1] = {index = index, record = record} end
    table.sort(lines, function(a, b) return a.index < b.index end)
    local records = {}
    for _, entry in ipairs(lines) do records[#records + 1] = entry.record end
    lateNote(ctx, role, item)
    return records, item.meta, item.outcome, nil
  end
  local observed, cursor = item and item.lines or {}, item and item.cursor or 0
  local lateCount = 0
  local ok, records, meta, outcome, info = pcall(readLaunchFiles, ctx.deps, ctx.a.run, ctx.invocation, launch, directory, ctx.suite)
  local late = current and afterDeadline(ctx)
  if not ok then
    ctx.out('could not read ' .. launch .. ': ' .. tostring(records))
    records, meta, outcome, info = {}, nil, nil, nil
  end
  local lines = {}
  for index, record in pairs(observed) do lines[#lines + 1] = {index = index, record = record} end
  table.sort(lines, function(a, b) return a.index < b.index end)
  local merged = {}
  for _, entry in ipairs(lines) do
    merged[#merged + 1] = entry.record
  end
  local archive = info and info.lines or {}
  local extra = {}
  for index in pairs(archive) do extra[#extra + 1] = index end
  table.sort(extra)
  for _, index in ipairs(extra) do
    if observed[index] and json.encode(observed[index]) ~= json.encode(archive[index]) then
      ctx.rep:addProblem('result integrity: ' .. role .. ': line ' .. index .. ' of ' .. launch
        .. ' differs between what was read and its archived file (conflicting records)')
    end
    if not observed[index] then
      if late then
        lateCount = lateCount + 1
      else
        merged[#merged + 1] = archive[index]
      end
    end
  end
  if next(observed) then
    if not (info and info.present) then
      ctx.rep:addProblem('result integrity: ' .. role .. ': the lines of ' .. launch .. ' were observed but their file is missing or unreadable')
    elseif info.count < cursor then
      for index = info.count + 1, cursor do
        if not observed[index] then
          ctx.rep:addProblem('result integrity: ' .. role .. ': the file of ' .. launch .. ' has ' .. info.count
            .. ' of the ' .. cursor .. ' lines that were read, and line ' .. index .. ' cannot be supplied')
          break
        end
      end
    end
  end
  if late then
    if item then
      lateNote(ctx, role, item, lateCount)
    elseif lateCount > 0 then
      ctx.rep:addNote(role .. ': ' .. lateCount .. ' line(s) of ' .. launch
        .. ' first appeared after the deadline and are not counted')
    end
    return merged, item and item.meta, item and item.outcome, info
  end
  return merged, meta or (item and item.meta), outcome, info
end

local function buildReport(ctx)
  local rep, ctl = ctx.rep, ctx.ctl
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    for _, item in ipairs(ctl.history) do
      if item.role == role.role and (item.restartRequest or item.outcome == 'restarted') then
        local records, meta, terminal, evidence = {}, nil, nil, nil
        if ctx.suite then records, meta, terminal, evidence = launchResult(ctx, role.role, item.launch, item.dir) end
        local observed = ctx.launches[item.launch]
        local outcome = item.outcome
        if (observed and observed.failedStop) or (terminal == 'stopped' and evidence.reason ~= 'unloaded') then
          outcome = 'stopped'
        end
        rep:addLaunch(role.role, item.launch, records, outcome, meta, item.dir, item.verified)
      end
    end
    if c and c.launch then
      collectLogs(ctx, c)
      local records, meta, outcome = {}, nil, nil
      if ctx.suite then
        records, meta, outcome = launchResult(ctx, role.role, c.launch, c.protocol, true)
        local item = ctx.launches[c.launch]
        outcome = outcome or (item and item.outcome)
      end
      if not outcome then
        for _, item in ipairs(ctl.history) do
          if item.launch == c.launch and (item.outcome == 'ended' or item.outcome == 'closed') then outcome = item.outcome end
        end
      end
      rep:addLaunch(role.role, c.launch, records, outcome, meta, c.dir, c.verified == true)
    end
  end
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    if c and c.launch and ctx.suite then
      local ok, moved, reason = pcall(rep.collectShots, rep, c.root, ctx.a.run, role.role, c.capture)
      if not ok then ctx.out('could not collect screenshots: ' .. tostring(moved))
      elseif not moved then ctx.out('screenshots for ' .. role.role .. ' refused: ' .. tostring(reason)) end
    end
  end
end

local function writeHandoff(ctx)
  local c = ctx.ctl.clients[ctx.ownRole.role]
  local box = {run = ctx.a.run, launch = c.launch, heartbeat = ctx.sys.now(), go = json.null, joinNow = false,
    startNow = false, leaveNow = false, over = false, handoff = true, signals = {}, store = {}, requests = {}}
  ctx.deps.files.writeAtomic(c.protocol .. '/mailbox.json', json.encode(box))
end

local function cleanup(ctx, failure, handoff)
  local ctl, sys = ctx.ctl, ctx.sys
  ctx.knownFailure = failure
  if handoff then
    local ok, err = pcall(writeHandoff, ctx)
    if not ok then
      failure = failure or ('cannot hand over to MCP: ' .. tostring(err))
      handoff = false
    end
  end
  if not handoff then
    ctl.over = true
    safeTick(ctx)
    if ctx.suite and not ctx.tickBroken then
      settle(ctx, 30, function() return not allOutcomes(ctx) end)
    end
    local own = ctx.ownRole and ctl.clients[ctx.ownRole.role]
    if own and not ctx.tickBroken then
      settle(ctx, 30, function()
        local s = own.status
        return (own.leaveNow == true and s ~= nil and s.session == true) or (s ~= nil and s.phase == 'joining')
      end)
    end
    if not ctx.tickBroken then settle(ctx, 120, function() return anyJob(ctx) end) end
  end
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    local command
    if role.kind == 'extra' then
      command = {ctx.clientsBin, 'stop', role.name, '--unit-prefix', 'arcade-playtest-' .. ctx.a.run}
    elseif c and c.primaryOwner then
      command = {ctx.clientsBin, 'primary-stop', '--launch', c.launch, '--owner', c.primaryOwner}
    end
    if command then
      local ok, text = sys.run(command, 120)
      if not ok then
        ctx.incomplete = true
        addProblem(ctx, 'could not stop ' .. role.name .. ': ' .. tail(tostring(text), 300))
      end
    end
  end
  if ctx.tickError then addProblem(ctx, ctx.tickError) end
  local built, err = pcall(function()
    pcall(observe, ctx)
    local ended = failure and failure:match('^(%S+): game process ended$')
    if ended and ctx.suite then
      local c = ctl.clients[ended]
      local item = c and c.launch and ctx.launches[c.launch]
      if item and item.outcome == 'completed' then failure = nil end
    end
    if failure then ctx.rep:setFailure(failure) end
    buildReport(ctx)
  end)
  if not built then addProblem(ctx, 'could not build the report: ' .. tostring(err)) end
  local issued = {}
  for _, role in ipairs(ctx.roles) do
    local c = ctl.clients[role.role]
    if c and c.launch then issued[c.launch] = true end
  end
  for _, item in ipairs(ctl.history) do issued[item.launch] = true end
  local paths = {}
  for path in pairs(ctx.created) do paths[#paths + 1] = path end
  table.sort(paths)
  for _, path in ipairs(paths) do
    if not (handoff and path:match('/mailbox%.json$')) then
      local removed, kind, why = removeCreated(sys, path, ctx.a.run, issued)
      if kind == 'foreign' then
        ctx.out('left ' .. path .. ': ' .. tostring(why))
      elseif not removed then
        if kind == 'failed' then ctx.incomplete = true end
        addProblem(ctx, 'could not remove ' .. path .. ': ' .. tostring(why))
      end
    end
  end
  stopManagedServer(ctx)
  return failure
end

local function startupExpired(ctx, step)
  if ctx.sys.mono() >= ctx.deadline then
    return finishEarly(ctx, 'startup deadline exceeded (' .. STARTUP_SECONDS .. ' s) before ' .. step)
  end
end

local function limited(ctx, seconds)
  return math.max(1, math.min(seconds, ctx.deadline - ctx.sys.mono()))
end

local function managedClientsHome(sys, path)
  if ('/' .. path .. '/'):find('/../', 1, true) or path:find('\n', 1, true) then
    return nil, 'invalid managed client path ' .. path
  end
  -- Keep symlinks visible so the client tree checks can reject them before writing.
  local ok, text = sys.run({'realpath', '-ms', '--', path})
  local root = ok and text:match('^(/[^\n]*)\n$')
  if not root then return nil, 'cannot resolve the managed client directory: ' .. tostring(text) end
  return root
end

local function runLocked(a, deps, out)
  local sys = deps.sys
  local function pendingPublication(info, run)
    return needsPublication(publicationStatus(deps, reportClaim(info, run)))
  end
  for _, run in ipairs(deps.state.unfinished(deps.stateDir, pendingPublication)) do
    local ok, done, why = pcall(recoverOne, deps, run, out)
    if not ok or done == nil then
      out('Playtest run refused: recovering the interrupted run ' .. run .. ' failed: ' .. tostring(ok and why or done))
      return 1
    end
  end
  local journal = deps.state.new(deps.stateDir, a.run)
  local ctx = newContext(a, deps, journal, out)
  ctx.deadline = ctx.startMono + STARTUP_SECONDS
  local invalid = validate(a, sys)
  if invalid then return finishEarly(ctx, invalid) end
  journal:record('run', {mode = a.mode, suite = a.suite, report = ctx.reportDir, keep = a.keep,
    checkout = a.checkout, publication = true})
  local claimed, claimError = pcall(function()
    ctx.rep = deps.report.new{dir = ctx.reportDir, suite = a.suite, mode = a.mode, run = a.run}
    ctx.claim = {dir = ctx.reportDir, run = a.run, identity = deps.files.reportDirectory(ctx.reportDir),
      key = realSys.serviceOwner()}
    journal:record('run', {reportIdentity = ctx.claim.identity, reportKey = ctx.claim.key})
    deps.files.claimReport(ctx.claim)
    deps.files.stageReport(ctx.claim,'report.txt',provisional(a.run))
  end)
  if not claimed then
    local message = 'Playtest run ' .. a.run .. ' failed: ' .. tostring(claimError)
    local diagnostic = deps.err or out
    diagnostic(message)
    return 1
  end
  local managed, signIn = a.mode ~= 'game', a.mode == 'sign-in'
  local clientsHome, ownRoot = deps.clientsHome, deps.ownRoot
  if managed then
    local root, err = managedClientsHome(sys, clientsHome)
    if not root then return finishEarly(ctx, err) end
    clientsHome = root:gsub('/$', '')
    ownRoot = clientsHome .. '/primary/current'
    local ok, text = sys.run({ctx.clientsBin, 'primary-preflight', '--port', tostring(PRIMARY_PORT)}, limited(ctx, 120))
    if not ok then return finishEarly(ctx, 'primary preflight failed: ' .. tail(tostring(text), 1000)) end
    local late = startupExpired(ctx, 'staging the server or preparing sign-in')
    if late then return late end
  end

  if a.mode == 'suite' then
    local argv = {'env', '-u', 'PLAYTEST_SERVER_UNIT', '-u', 'PLAYTEST_SERVER_BIND_TO', '-u', 'PLAYTEST_SERVER_OWNER',
      'PLAYTEST_KEEP=' .. a.keep}
    if a.managedServer then
      local claim = {type = 'server', name = a.serverUnit, conductor = conductorUnit(a.run), owner = realSys.serviceOwner()}
      local status = deps.ownership:serverUnitStatus(claim)
      if status ~= 'absent' then
        return finishEarly(ctx, 'cannot reserve managed server unit ' .. a.serverUnit .. ' (' .. status .. ')')
      end
      journal:record('unit', claim)
      ctx.serverClaim = claim
      argv[#argv + 1] = 'PLAYTEST_SERVER_UNIT=' .. claim.name
      argv[#argv + 1] = 'PLAYTEST_SERVER_BIND_TO=' .. claim.conductor
      argv[#argv + 1] = 'PLAYTEST_SERVER_OWNER=' .. claim.owner
    end
    argv[#argv + 1] = a.stage
    for _, value in ipairs(a.stageArgs) do argv[#argv + 1] = value end
    local ok, text, code = sys.run(argv, limited(ctx, STAGE_SECONDS))
    if not ok then
      return finishEarly(ctx, code == 'timeout' and 'stage timed out after ' .. STAGE_SECONDS .. ' s'
        or 'stage failed (' .. tostring(code) .. '): ' .. tail(tostring(text), 2000))
    end
    local late = startupExpired(ctx, 'checking the snapshot')
    if late then return late end
    if not exists(a.keep .. '/' .. a.suite .. '.lua') then
      return finishEarly(ctx, 'the staged snapshot has no ' .. a.suite .. '.lua in ' .. a.keep)
    end
    local declaration = readAll(a.keep .. '/' .. a.suite .. '.clients.json')
    local list, err = deps.roles.parse(declaration, 2)
    if not list then return finishEarly(ctx, a.suite .. '.clients.json: ' .. tostring(err)) end
    ctx.roles = list
    local commit = readAll(a.keep .. '/COMMIT')
    commit = commit and commit:match('^%s*([^\r\n]-)%s*[\r\n]') or commit and commit:match('^%s*(.-)%s*$')
    if not commit or commit == '' then return finishEarly(ctx, 'the staged snapshot did not record its COMMIT') end
    ctx.rep:setCommit(commit)
    journal:record('run', {commit = commit})
  else
    ctx.roles = assert(deps.roles.parse(nil, 2))
  end
  ctx.rep:setRoles(ctx.roles)
  for _, role in ipairs(ctx.roles) do if role.kind == 'own' then ctx.ownRole = role end end

  if not signIn then
    local serverDeadline = sys.mono() + SERVER_WAIT_SECONDS
    local deadline = math.min(serverDeadline, ctx.deadline)
    local serverPort = tonumber(a.serverPort)
    local serverReady
    while sys.mono() < deadline do
      serverReady = deps.ownership:serverOk(a.serverUnit, serverPort, ctx.serverClaim)
      local remaining = deadline - sys.mono()
      if serverReady or remaining <= 0 then break end
      sys.sleep(math.min(TICK_SECONDS, remaining))
    end
    if not serverReady then
      local waited = ctx.deadline < serverDeadline and ' (startup deadline reached)'
        or ' after waiting ' .. SERVER_WAIT_SECONDS .. ' s'
      return finishEarly(ctx, 'the test server unit ' .. a.serverUnit .. ' does not own active loopback TCP and UDP listeners on port '
        .. a.serverPort .. waited)
    end
  end
  local ok, text
  if managed then
    ok, text = sys.run({ctx.clientsBin, 'primary-prepare', '--port', tostring(PRIMARY_PORT)}, limited(ctx, 120))
    if not ok then return finishEarly(ctx, 'primary client could not be prepared: ' .. tail(tostring(text), 1000)) end
    local late = startupExpired(ctx, 'checking the primary client')
    if late then return late end
    ok, text = sys.run({ctx.clientsBin, 'check', 'primary'}, limited(ctx, 120))
  else
    ok, text = sys.run({ctx.clientsBin, 'own-check'}, limited(ctx, 120))
  end
  if not ok then return finishEarly(ctx, 'own client check failed: ' .. tail(tostring(text), 1000)) end
  local late = startupExpired(ctx, 'the extra client checks')
  if late then return late end
  for _, role in ipairs(ctx.roles) do
    if role.kind == 'extra' then
      late = startupExpired(ctx, 'the checks of ' .. role.name)
      if late then return late end
      ok, text = sys.run({ctx.clientsBin, 'create', role.name, tostring(role.slot)}, limited(ctx, 120))
      if not ok then return finishEarly(ctx, role.name .. ' could not be created: ' .. tail(tostring(text), 1000)) end
      ok, text = sys.run({ctx.clientsBin, 'check', role.name}, limited(ctx, 60))
      if not ok then return finishEarly(ctx, role.name .. ' check failed: ' .. tail(tostring(text), 1000)) end
    end
  end
  for _, role in ipairs(ctx.roles) do
    late = startupExpired(ctx, 'installing into ' .. role.name)
    if late then return late end
    local root = role.kind == 'own' and ownRoot or clientsHome .. '/' .. role.name .. '/current'
    local argv = {'bash', ctx.installer}
    if a.mode == 'suite' then argv[#argv + 1], argv[#argv + 2] = '--suites', a.keep end
    argv[#argv + 1] = root
    ok, text = sys.run(argv, limited(ctx, 120))
    if not ok then return finishEarly(ctx, 'install into ' .. root .. ' failed: ' .. tail(tostring(text), 1000)) end
  end
  late = startupExpired(ctx, 'starting the clients')
  if late then return late end

  ctx.ctl = deps.clientctl.new{sys = sys, files = deps.files, ownership = deps.ownership, state = journal,
    dir = ctx.reportDir, run = a.run, invocation = ctx.invocation, suite = a.suite,
    serverPort = tonumber(a.serverPort), serverUnit = a.serverUnit, serverLog = a.serverLog, serverClaim = ctx.serverClaim,
    clientsBin = ctx.clientsBin, roles = ctx.roles, ownRoot = ownRoot, clientsHome = clientsHome,
    ownLauncherLog = deps.ownLauncherLog, primaryManaged = managed, primaryPort = PRIMARY_PORT, signIn = signIn}
  local failure
  for _, role in ipairs(ctx.roles) do
    if sys.mono() >= ctx.deadline then
      failure = 'startup deadline exceeded (' .. STARTUP_SECONDS .. ' s) before starting ' .. role.role
      break
    end
    local started, startOk, reason = pcall(ctx.ctl.start, ctx.ctl, role.role)
    if not started then failure = 'cannot start ' .. role.role .. ': ' .. tostring(startOk); break end
    if startOk == false then failure = reason or ctx.ctl.failed or ('cannot start ' .. role.role); break end
  end
  local succeeded = false
  if not failure then
    if signIn then out('Sign in to BeamMP in the managed game window. Close the game when finished.') end
    local done, reason = loop(ctx)
    if done then succeeded = true else failure = reason end
  end
  if failure then ctx.out('Playtest run failed: ' .. failure) end
  failure = cleanup(ctx, failure, succeeded and a.mode == 'game')

  if a.mode == 'game' then
    local c = ctx.ctl.clients[ctx.ownRole.role]
    local joined = false
    pcall(function() joined = ctx.ctl:joined(ctx.ownRole.role) end)
    ctx.rep:setGame{joined = joined or ctx.matched == true, matched = ctx.matched == true,
      phase = c and c.status and c.status.phase or 'none'}
  end
  if ctx.fps then ctx.rep:fps(ctx.fps) end
  local code, problems = finalizeReport(ctx)
  pcall(function()
    showReport(ctx)
    if code == 0 then
      ctx.out(signIn and 'Managed sign-in window closed.' or 'Playtest passed.')
    else
      ctx.out('Playtest failed:')
      for _, problem in ipairs(problems) do ctx.out('  ' .. problem) end
    end
  end)
  return code
end

function M.run(argv, deps)
  deps = deps or defaults()
  local out = deps.out or print
  local a, err = parse(argv)
  if not a then out(err); return 1 end
  if not a.run or not a.run:match('^[A-Za-z0-9_-]+$') then out('invalid run name'); return 1 end
  if a.mode == 'recover' then return recover(a.run, deps, out) end
  deps.sys.run({'mkdir', '-p', '-m', '700', '--', (deps.lockPath:match('^(.*)/[^/]*$'))})
  local handle = (deps.lock or M.lock)(deps.lockPath)
  if not handle then
    out('Another playtest run is active.')
    return 1
  end
  local ok, code = xpcall(runLocked, debug.traceback, a, deps, out)
  M.unlock(handle)
  if not ok then
    out('Playtest run failed: ' .. tostring(code))
    return 1
  end
  return code
end

if arg and arg[0] and source == '@' .. arg[0] then
  io.stdout:setvbuf('line')
  local list = {}
  for i = 1, #arg do list[i] = arg[i] end
  os.exit(M.run(list))
end

return M
