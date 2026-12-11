package.path = 'probes/playtest/conductor/?.lua;probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local json = require('json')
local files = require('files')
local state = require('state')
local roles = require('roles')
local ownership = require('ownership')
local realSys = require('sys')
local main = require('main')
local report = require('report')

local COMMIT = '0123456789abcdef0123456789abcdef01234567'

local function eq(actual, expected, message)
  assert(actual == expected, (message or 'value') .. (': expected %s, got %s'):format(tostring(expected), tostring(actual)))
end

local function sh(...)
  local ok, out = realSys.run({...})
  assert(ok, out)
  return out
end

local function read(path)
  local f, err, code = io.open(path, 'rb')
  if not f and code == 2 then return nil end
  assert(f, err)
  local text = assert(f:read('*a'))
  assert(f:close())
  return text
end

local function write(path, text, append)
  local f = assert(io.open(path, append and 'ab' or 'wb'))
  assert(f:write(text))
  assert(f:close())
end

local function exists(path)
  local f = io.open(path, 'rb')
  if f then f:close() end
  return f ~= nil
end

local function contains(text, needle, message)
  assert(text and text:find(needle, 1, true), (message or 'missing') .. ': ' .. needle)
end

local function absent(text, needle, message)
  assert(not (text and text:find(needle, 1, true)), (message or 'unexpected') .. ': ' .. needle)
end

local tmp = sh('mktemp', '-d'):match('^([^\n]+)')
local serial = 0

local function newWorld(o)
  o = o or {}
  serial = serial + 1
  local dir = tmp .. '/w' .. serial
  local w = {dir = dir, time = 0, epoch = 1800000000, calls = {}, limits = {}, events = {}, out = {},
    run = o.run or 'demo-20261129-100000-abc123', mode = o.mode or 'suite', joined = {}, serverOk = true,
    stops = {}, installs = {}, checks = {}, timed = {}, published = {}, lineBuffers = {}, alive = {}, refuse = {},
    missing = {}, stopFails = {}, outTimes = {}, pids = 0}
  w.checkout, w.base = dir .. '/checkout', dir .. '/base'
  w.keep, w.report = w.checkout .. '/.playtest/keep', w.checkout .. '/.playtest/' .. w.run
  w.serverLog = w.checkout .. '/.playtest/server.log'
  w.stateDir, w.lockPath = dir .. '/state', dir .. '/lock/arcade-playtest.lock'
  w.legacyRoot, w.clientsHome = dir .. '/own', dir .. '/clients'
  w.ownRoot = w.mode == 'game' and w.legacyRoot or w.clientsHome .. '/primary/current'
  w.legacyLauncherLog = dir .. '/own-launcher.log'
  w.ownLauncherLog = w.mode == 'game' and w.legacyLauncherLog or w.clientsHome .. '/primary/launcher/Launcher.log'
  w.clientsBin, w.installer = w.base .. '/probes/playtest/clients', w.base .. '/probes/playtest/install.sh'
  sh('mkdir', '-p', w.checkout .. '/.playtest', w.checkout .. '/scripts', w.base .. '/probes/playtest', w.legacyRoot,
    w.ownRoot, w.clientsHome .. '/primary/launcher', w.clientsHome .. '/slot1/current', w.clientsHome .. '/slot1/launcher',
    w.clientsHome .. '/slot2/current', w.clientsHome .. '/slot2/launcher', dir .. '/lock')
  write(w.serverLog, '')
  w.clientsJson = o.clients
  w.managedServer = o.managedServer
  w.serverUnit = 'arcade-' .. w.run .. '-server.service'
  w.conductorUnit = 'arcade-playtest-' .. w.run .. '.service'

  function w:event(name) self.events[#self.events + 1] = name end
  function w:count(name)
    local n = 0
    for _, e in ipairs(self.events) do if e == name then n = n + 1 end end
    return n
  end
  function w:index(name)
    for i, e in ipairs(self.events) do if e == name then return i end end
  end
  function w:at(seconds, fn) self.timed[#self.timed + 1] = {at = seconds, fn = fn} end

  w.stage = function(self, argv, limit)
    self:event('stage')
    self.time = self.time + (self.stageCost or 0)
    local nextArg = 2
    for _, variable in ipairs({'PLAYTEST_SERVER_UNIT', 'PLAYTEST_SERVER_BIND_TO', 'PLAYTEST_SERVER_OWNER'}) do
      eq(argv[nextArg], '-u')
      eq(argv[nextArg + 1], variable)
      nextArg = nextArg + 2
    end
    eq(argv[nextArg], 'PLAYTEST_KEEP=' .. self.keep)
    if self.managedServer then
      eq(argv[nextArg + 1], 'PLAYTEST_SERVER_UNIT=' .. self.serverUnit)
      eq(argv[nextArg + 2], 'PLAYTEST_SERVER_BIND_TO=' .. self.conductorUnit)
      local owner = assert(argv[nextArg + 3]:match('^PLAYTEST_SERVER_OWNER=([a-f0-9]+)$'))
      eq(#owner, 24)
      local journal = assert(state.open(self.stateDir, self.run))
      local claimed = false
      for _, entry in ipairs(journal:records()) do
        local claim = entry.value
        if entry.kind == 'unit' and type(claim) == 'table' and claim.type == 'server'
          and claim.name == self.serverUnit and claim.owner == owner then claimed = true end
      end
      assert(claimed, 'journal ownership must be recorded before the stager can create a unit')
      self.serverOwner = owner
      nextArg = nextArg + 3
    end
    eq(argv[nextArg + 1], self.checkout .. '/scripts/server')
    eq(argv[nextArg + 2], 'start-test')
    sh('mkdir', '-p', self.keep)
    write(self.keep .. '/demo.lua', 'return {}\n')
    write(self.keep .. '/COMMIT', COMMIT .. '\n')
    if self.clientsJson then write(self.keep .. '/demo.clients.json', self.clientsJson) end
    return true, 'staged\n', 0
  end
  w.curl = function() return false, '', 7 end

  local sys = {systemdQuote = realSys.systemdQuote}
  function sys.now() return w.epoch + w.time end
  function sys.mono() return w.time end
  function sys.sleep(s)
    w.time = w.time + s
    if w.realCtl and w.ctl then
      for _, item in ipairs(w.timed) do
        if not item.done and w.time >= item.at then item.done = true; item.fn(w, w.ctl) end
      end
    end
  end
  function sys.run(argv, limit)
    local call = {}
    for i, v in ipairs(argv) do call[i] = v end
    w.calls[#w.calls + 1] = call
    w.limits[#w.calls] = limit
    local first, second = argv[1], argv[2]
    if first == 'env' and (second == '-u' or second and second:match('^PLAYTEST_KEEP=')) then
      return w.stage(w, argv, limit)
    elseif first == w.clientsBin then
      if second == 'primary-preflight' or second == 'primary-prepare' then
        eq(table.concat(argv,' ',3),'--port 4450')
        w:event(second)
        return true,'',0
      elseif second == 'primary-stop' then
        eq(argv[3],'--launch')
        w:event('primary-stop:' .. argv[4])
        return true,'',0
      elseif second == 'primary-status' then
        local pid = tonumber(argv[8])
        if w.alive[pid] then return true,'',0 end
        if argv[#argv] == '--sign-in' then
          w:event('sign-in exit')
          if w:count('sign-in exit') == 1 then return false,'',4 end
          if w.exitFailure then return false,w.exitFailure,1 end
        end
        return false,'',3
      elseif second == 'own-check' or (second == 'check' and argv[3] == 'primary') then
        w:event('own-check')
        w.time = w.time + (w.ownCheckCost or 0)
        return not w.ownCheckFails, w.ownCheckFails and 'own game closed' or 'ok\n', w.ownCheckFails and 1 or 0
      elseif second == 'check' then
        w:event('check:' .. argv[3])
        local bad = w.checks[argv[3]] == false or w.missing[argv[3]]
        return not bad, bad and 'missing client folder' or 'ok\n', bad and 1 or 0
      elseif second == 'create' then
        w:event('create:' .. argv[3])
        eq(argv[4], argv[3]:match('%d+'))
        w.missing[argv[3]] = nil
        return true, 'ok\n', 0
      elseif second == 'stop' then
        w:event('stop:' .. argv[3])
        eq(argv[4], '--unit-prefix')
        eq(argv[5], 'arcade-playtest-' .. w.run)
        w.stops[#w.stops + 1] = argv[3]
        if w.stopFails[argv[3]] then return false, 'cannot stop', 1 end
        return true, '', 0
      end
      error('unexpected clients command ' .. tostring(second))
    elseif first == 'bash' and second == w.installer then
      local root = argv[#argv]
      local suites = argv[3] == '--suites' and argv[4] or nil
      w:event('install:' .. (root == w.ownRoot and 'own' or root:match('/(slot%d)/current$') or root))
      w.installs[#w.installs + 1] = {root = root, suites = suites}
      w.time = w.time + (w.installCost or 0)
      return true, '', 0
    elseif first == 'curl' then
      w:event('curl')
      return w.curl(w, argv)
    elseif first == 'systemctl' then
      eq(argv[2], '--user')
      if argv[3] == 'show' then
        eq(argv[#argv], w.serverUnit)
        if w.serverStopAttempted and w.afterStopState == 'unknown' then
          return false, 'user manager temporarily unavailable', 1
        end
        if not w.serverOwner and not w.foreign then
          return true, 'Id=' .. w.serverUnit .. '\nLoadState=not-found\n', 0
        end
        local description = w.foreign and 'Foreign service' or 'Arcade playtest server ' .. w.serverOwner
        local binding = w.badServerBinding or w.conductorUnit
        local active = w.serverStopAttempted and w.afterStopState or w.unitState or 'active'
        return true, 'Id=' .. w.serverUnit .. '\nLoadState=loaded\nTransient=yes\nRemainAfterExit=yes\nCollectMode=inactive\nDescription='
          .. description .. '\nBindsTo=' .. binding .. '\nAfter=' .. w.conductorUnit
          .. ' other.service\nActiveState=' .. active
          .. '\nMainPID=77\nControlGroup=/unit/server\n', 0
      end
      if argv[3] == 'reset-failed' then
        eq(argv[#argv], w.serverUnit)
        w:event('reset-failed:' .. w.serverUnit)
        w.serverOwner = nil
        return true, '', 0
      end
      eq(argv[3], 'stop')
      eq(argv[4], '--')
      w:event('systemctl-stop:' .. argv[5])
      if argv[5] == w.serverUnit then
        if w.failServerStop then return false, 'busy', 1 end
        if w.replaceAfterStop then w.foreign = true end
        w.serverStopAttempted = true
        if w.unitState ~= 'failed' and not w.afterStopState then w.serverOwner = nil end
      end
      if w.systemctl then return w.systemctl(w, argv[5]) end
      return true, '', 0
    elseif first == 'ss' and w.managedServer then
      eq(second, '-ltunpH')
      local tcp = 'tcp LISTEN 0 128 127.0.0.1:30814 *:* users:(("BeamMP-Server",pid=77,fd=5))\n'
      local udp = 'udp UNCONN 0 0 127.0.0.1:30814 *:* users:(("BeamMP-Server",pid=77,fd=6))\n'
      if w.socket == 'wildcard' then
        return true, tcp .. udp .. udp:gsub('127%.0%.0%.1:', '*:')
      elseif w.socket == 'missing UDP' then
        return true, tcp
      elseif w.socket == 'foreign PID' then
        return true, tcp .. udp:gsub('pid=77', 'pid=88')
      end
      return true, tcp .. udp
    elseif first == 'kill' and argv[2] == '-0' then
      return w.alive[tonumber(argv[#argv])] == true, '', 0
    elseif first == 'kill' then
      w:event('kill')
      if w.onKill then w.onKill(w, argv) end
      return true, '', 0
    end
    return realSys.run(argv, limit)
  end
  w.sys = sys

  local function ident(self, role)
    local c = self.ctl.clients[role]
    return {run = self.run, launch = c.launch, invocation = self.ctlOpts.invocation}
  end
  local function merge(target, extra)
    for k, v in pairs(extra or {}) do target[k] = v end
    return target
  end
  function w:launch(role) return self.ctl.clients[role].launch end
  function w:putMeta(role, required, sum, override)
    local value = merge(ident(self, role), {required = required or {}, timeoutSum = sum or 100})
    write(self.ctl.clients[role].protocol .. '/meta.json', json.encode(merge(value, override)))
  end
  function w:putOutcome(role, outcome, override)
    local value = merge(ident(self, role), {outcome = outcome, reason = outcome == 'stopped' and 'over' or nil})
    write(self.ctl.clients[role].protocol .. '/outcome.json', json.encode(merge(value, override)))
  end
  function w:putLines(role, list, override)
    local c = self.ctl.clients[role]
    local buffer = self.lineBuffers[c.launch] or ''
    for _, line in ipairs(list) do
      line = merge(merge({}, line), ident(self, role))
      line = merge(line, override)
      if line.at then line.at = self.epoch + line.at end
      buffer = buffer .. json.encode(line) .. '\n'
    end
    self.lineBuffers[c.launch] = buffer
    write(c.protocol .. '/demo.lines.jsonl', buffer)
  end
  function w:status(role, value) self.ctl.clients[role].status = value end
  function w:restart(role)
    local ctl, c = self.ctl, self.ctl.clients[role]
    for _, name in ipairs({'demo.lines.jsonl', 'meta.json', 'outcome.json'}) do
      local text = read(c.protocol .. '/' .. name)
      if text then write(c.dir .. '/' .. name, text) end
    end
    write(c.dir .. '/beamng.log', 'final game line ' .. c.launch .. '\n')
    write(c.dir .. '/Launcher.log', 'final launcher line ' .. c.launch .. '\n')
    table.insert(ctl.history, {role = role, launch = c.launch, dir = c.dir, outcome = 'restarted', verified = not self.unverified})
    self.newLaunch(ctl, c)
  end
  function w:ended(role)
    local c = self.ctl.clients[role]
    table.insert(self.ctl.history, {role = role, launch = c.launch, dir = c.dir, outcome = 'ended'})
    self.ctl.failed = role .. ': game process ended'
    self.ctl.over = true
  end
  function w:finish(role, lines, required, sum)
    self:putMeta(role, required, sum)
    self:putLines(role, lines)
    self:putOutcome(role, 'completed')
  end

  function w.newLaunch(ctl, c)
    c.serial = c.serial + 1
    c.launch = w.run .. '-' .. c.role .. '-' .. c.serial
    c.dir = w.ctlOpts.dir .. '/' .. c.launch
    c.status, c.leaveNow, c.pending, c.job, c.prepared, c.ended = nil, false, nil, nil, false, false
    c.verified = not w.unverified
    if c.spec.kind == 'own' then c.launcherOffset = w.launcherOffset end
    if c.spec.kind == 'extra' then
      w.ctlOpts.state:record('unit','arcade-playtest-' .. w.run .. '-' .. c.spec.name .. '-game.service')
      w.ctlOpts.state:record('unit','arcade-playtest-' .. w.run .. '-' .. c.spec.name .. '-launcher.service')
    end
    w.ctlOpts.state:record('client', {role = c.role, name = c.spec.name, launch = c.launch, dir = c.dir, root = c.root})
    for _, name in ipairs({'join.json', 'mailbox.json'}) do w.ctlOpts.state:record('file', c.protocol .. '/' .. name) end
    if w.refuse[c.role] then
      ctl.failed, ctl.over = c.role .. ': unsafe own folder', true
      return
    end
    sh('mkdir', '-p', c.dir, c.protocol)
    if w.mode ~= 'game' then
      local captured, identity = pcall(files.captureFolder, c.root, w.run, c.capture)
      assert(captured, identity)
      c.capture = c.capture or identity
    end
    for _, name in ipairs({'join.json', 'mailbox.json', 'status.json', 'meta.json', 'requests.jsonl', 'outcome.json',
      'demo.lines.jsonl'}) do write(c.protocol .. '/' .. name, '') end
    for _, name in ipairs({'mailbox.json', 'join.json'}) do w.ctlOpts.state:record('created', c.protocol .. '/' .. name) end
    for _, name in ipairs({'join.json', 'mailbox.json'}) do
      write(c.protocol .. '/' .. name, json.encode({run = w.run, launch = c.launch}))
    end
    c.prepared = true
    w.pids = w.pids + 1
    c.gamePid = 7000 + w.pids
    w.alive[c.gamePid] = true
  end

  w.clientctl = {new = function(opts)
    w.ctlOpts = opts
    local ctl = {clients = {}, history = {}, requests = {}, over = false}
    w.ctl = ctl
    for _, r in ipairs(opts.roles) do
      local root = r.kind == 'own' and opts.ownRoot or opts.clientsHome .. '/' .. r.name .. '/current'
      ctl.clients[r.role] = {role = r.role, spec = r, root = root, protocol = root .. '/settings/arcade-playtest',
        launcherLog = r.kind == 'own' and opts.primaryManaged and w.ownLauncherLog or nil, serial = 0, leaveNow = false}
    end
    function ctl:start(role)
      w:event('start:' .. role)
      w.newLaunch(self, self.clients[role])
      if w.onStart then w.onStart(w, self, self.clients[role]) end
      return not self.failed, self.failed
    end
    function ctl:joined(role) return w.joined[role] == true end
    function ctl:tick(now)
      w.ticks = (w.ticks or 0) + 1
      if w.tickFailsOnceOver and self.over then error('late boom') end
      if w.failOnOver and self.over and not self.failed then self.failed = 'you: second port ownership failed' end
      if w.tickError and (w.ticks == w.tickError or w.tickErrorAlways and w.ticks > w.tickError) then error('boom') end
      for _, item in ipairs(w.timed) do
        if not item.done and w.time >= item.at then item.done = true; item.fn(w, self) end
      end
      if w.script then w.script(w, self, now) end
      if not self.over then
        for role, c in pairs(self.clients) do
          local done = read(c.protocol .. '/outcome.json')
          done = done and json.decode(done)
          done = type(done) == 'table' and done.run == w.run and done.launch == c.launch
            and done.invocation == opts.invocation and done.outcome == 'completed'
          if c.prepared and c.gamePid and not c.ended and not done
            and not (opts.sys.run({'kill', '-0', '--', tostring(c.gamePid)})) then
            c.ended = true
            table.insert(self.history, {role = role, launch = c.launch, dir = c.dir, outcome = 'ended'})
            self.failed, self.over = self.failed or role .. ': game process ended', true
          end
        end
      end
      for role, c in pairs(self.clients) do
        if c.launch and c.prepared then
          write(c.protocol .. '/mailbox.json', json.encode({run = w.run, launch = c.launch, heartbeat = now,
            over = self.over, leaveNow = c.leaveNow == true}))
          local list = w.published[role] or {}
          w.published[role] = list
          list[#list + 1] = {leaveNow = c.leaveNow == true, over = self.over, time = w.time,
            session = c.status and c.status.session}
        end
      end
      return not self.failed, self.failed
    end
    return ctl
  end}

  w.ownership = {serverOk = function(_, unit, port)
    w:event('server-ok')
    eq(unit, 'test-server')
    eq(port, 30814)
    return w.serverOk and w:count('server-ok') > (w.serverUnreadyChecks or 0)
  end}
  if w.managedServer then w.ownership = ownership.new{sys = sys} end

  function w:argv(extra)
    local a
    if self.mode == 'sign-in' then
      a = {'sign-in', '--run', self.run, '--checkout', self.checkout}
    elseif self.mode == 'game' then
      a = {'game', '--run', self.run, '--checkout', self.checkout, '--server-port', '30814', '--server-unit', 'test-server',
        '--server-log', self.serverLog}
    else
      a = {'suite', '--run', self.run, '--suite', 'demo', '--checkout', self.checkout, '--keep', self.keep,
        '--report', self.report, '--server-port', '30814',
        '--server-log', self.serverLog, '--stage', self.checkout .. '/scripts/server', '--stage-arg', 'start-test'}
      if self.managedServer then
        a[#a + 1] = '--managed-server'
      else
        a[#a + 1], a[#a + 2] = '--server-unit', 'test-server'
      end
    end
    for _, v in ipairs(extra or {}) do a[#a + 1] = v end
    return a
  end
  function w:deps()
    return {sys = self.sys, files = files, state = state, ownership = self.ownership, clientctl = self.clientctl,
      report = report, roles = roles, json = json, base = self.base, lockPath = self.lockPath, stateDir = self.stateDir,
      ownRoot = self.legacyRoot, clientsHome = self.clientsHome, ownLauncherLog = self.legacyLauncherLog,
      out = function(text) self.out[#self.out + 1] = text; self.outTimes[#self.out] = self.time end}
  end
  function w:go(argv) return main.run(argv or self:argv(), self:deps()) end
  function w:reportText() return read(self.report .. '/report.txt') end
  function w:output() return table.concat(self.out, '\n') end
  function w:noStates()
    local ok, listing = realSys.run({'find', self.stateDir, '-name', '*.state'})
    return not ok or listing == ''
  end
  function w:unlocked()
    local handle = main.lock(self.lockPath)
    if handle then main.unlock(handle) end
    return handle ~= nil
  end
  function w:protocol(role) return self.ctl.clients[role].protocol end
  return w
end

local function managedPreflightTest()
  local w = newWorld()
  local run = w.sys.run
  function w.sys.run(argv, limit)
    if argv[1] == w.clientsBin and argv[2] == 'primary-preflight' then
      w:event('primary-preflight')
      return false, 'port 4450 is already in use', 1
    end
    return run(argv, limit)
  end
  eq(w:go(), 1)
  eq(w:count('primary-preflight'), 1)
  eq(w:count('stage'), 0, 'a primary conflict refuses before staging')
  eq(w:count('kill'), 0, 'preflight does not close an ordinary process')
  contains(w:output(), 'port 4450 is already in use')
end

local function managedRootSpellingTest()
  local w = newWorld()
  local original = w.deps
  function w:deps()
    local deps = original(self)
    deps.clientsHome = deps.clientsHome .. '///'
    return deps
  end
  w:at(2,function(self) self:finish('you',{{at=2,kind='pass',name='normalized'}},{you={'normalized'}}) end)
  eq(w:go(),0,w:output())
  eq(w.ctlOpts.ownRoot,w.ownRoot)
  assert(not exists(w:protocol('you') .. '/join.json'))
  assert(not exists(w:protocol('you') .. '/mailbox.json'))
end

local function signInTest(exitFailure)
  local w = newWorld({mode = 'sign-in'})
  w.exitFailure = exitFailure
  local protocol = w.ownRoot .. '/settings/arcade-playtest'
  local key = w.clientsHome .. '/primary/launcher/key'
  write(w.legacyLauncherLog, 'ordinary launcher data')
  w.realCtl = true
  w.clientctl = {new = function(opts)
    eq(opts.ownRoot, w.ownRoot)
    assert(opts.primaryManaged and opts.signIn)
    w.ctl = require("clientctl").new(opts)
    return w.ctl
  end}
  w.ownership.listener = function(_, port) eq(port,4450); return 11 end
  local output
  function w.sys.spawn(argv, path)
    eq(argv[1],w.clientsBin)
    eq(argv[2],'primary-start')
    local owner = argv[6]
    eq(table.concat(argv,' ',3),'--launch ' .. w.run .. '-you-1 --owner ' .. owner .. ' --port 4450 --auth account --bind-to arcade-playtest-' .. w.run .. '.service --sign-in')
    local units = {}
    for _, record in ipairs(assert(state.open(w.stateDir,w.run)):records()) do
      if record.kind == 'unit' then units[record.value.name] = record.value.owner end
    end
    local prefix = 'arcade-playtest-' .. w.run .. '-you-1-primary-'
    eq(units[prefix .. 'launcher.service'],owner)
    eq(units[prefix .. 'game.service'],owner)
    assert(not exists(protocol .. '/join.json') and not exists(protocol .. '/mailbox.json'))
    output = path
    return 40
  end
  function w.sys.wait(pid, block)
    eq(pid,40)
    write(output,'game_pid=10\ngame_start=1000\nlauncher_pid=11\nlauncher_start=2000\nlauncher_log_offset=0\n')
    w.alive[10] = true
    return true,0
  end
  w:at(2,function(self)
    write(key,'managed login')
    write(self.ownRoot .. '/beamng.log','manual sign-in log\n')
    self.alive[10] = false
  end)
  eq(w:go(),exitFailure and 1 or 0,w:output())
  eq(w:count('sign-in exit'),2)
  eq(w:count('stage'),0)
  eq(w:count('server-ok'),0)
  eq(w:count('primary-stop:' .. w.run .. '-you-1'),1)
  eq(w:count('kill'),0)
  eq(read(key),'managed login')
  eq(read(w.legacyLauncherLog),'ordinary launcher data')
  assert(not exists(protocol .. '/join.json') and not exists(protocol .. '/mailbox.json'))
  contains(w:output(),'Close the game when finished')
  contains(w:reportText(),exitFailure and 'Result: FAIL' or 'Result: PASS')
  if exitFailure then contains(w:output(),exitFailure) end
  eq(read(w.report .. '/logs/you-' .. w.run .. '-you-1/beamng.log'),'manual sign-in log\n')
end

local function lockTests()
  local w = newWorld()
  local handle = assert(main.lock(w.lockPath))
  assert(main.lock(w.lockPath) == nil, 'a second open file description cannot take the lock')
  local fd = handle.fd
  local info = read('/proc/self/fdinfo/' .. fd)
  local flags = tonumber(info:match('flags:%s*(%d+)'), 8)
  assert(math.floor(flags / 0x80000) % 2 == 1, 'lock fd carries O_CLOEXEC')
  local ok, out = realSys.run({'sh', '-c', 'test ! -e /proc/self/fd/' .. fd .. ' && echo closed'})
  assert(ok and out == 'closed\n', 'a child never holds the lock')
  main.unlock(handle)
  assert(w:unlocked())

  local held = assert(main.lock(w.lockPath))
  eq(w:go(), 1)
  contains(w:output(), 'Another playtest run is active.')
  assert(w:noStates(), 'no state file for the loser')
  eq(w:count('stage'), 0)
  assert(w.ctl == nil)
  main.unlock(held)
  assert(w:unlocked())
end

local function validationTests()
  local variants = {
    {'--suite', 'bad name'}, {'--suite', 'bad-name'}, {'--sha', 'abc'}, {'--sha', 'v'},
    {'--server-port', '0'}, {'--server-port', '65536'}, {'--server-port', 'x'}, {'--server-unit', 'bad unit'},
    {'--stage-arg', 'a$(id)'}, {'--keep', '/tmp/elsewhere'}, {'--report', '/tmp/elsewhere'},
    {'--server-log', '/tmp/elsewhere.log'}, {'--stage', '/bin/true'}, {'--checkout', '/nonexistent/checkout'},
    {'--run', 'bad run'},
  }
  for _, variant in ipairs(variants) do
    local w = newWorld()
    local argv = w:argv()
    local found = false
    for i = 1, #argv - 1 do
      if argv[i] == variant[1] then argv[i + 1], found = variant[2], true; break end
    end
    if not found then argv[#argv + 1], argv[#argv + 2] = variant[1], variant[2] end
    eq(w:go(argv), 1, table.concat(variant, ' '))
    eq(w:count('stage'), 0, 'stage ran for ' .. table.concat(variant, ' '))
    assert(w.ctl == nil and #w.installs == 0)
    assert(w:unlocked())
  end
  local w = newWorld()
  eq(w:go({'bogus'}), 1)
  eq(w:go({'suite', '--unknown', 'x'}), 1)
  eq(w:go({'suite', '--run'}), 1)
  local good = newWorld()
  for _, sha in ipairs({COMMIT, 'v1.2.3', 'v2.0.0-rc.1+build'}) do
    good = newWorld()
    good.script = function(g) g:finish('you', {}, {}, 10) end
    good.timed[1] = {at = 1, fn = function(g) g:finish('you', {{at = 1, kind = 'pass', name = 'a'}}, {you = {'a'}}) end}
    eq(good:go(good:argv({'--sha', sha})), 0, sha)
  end
end

local function stageTests()
  local w = newWorld()
  w.stage = function(self, argv, limit)
    self:event('stage')
    eq(limit, 900)
    return false, '', 'timeout'
  end
  eq(w:go(), 1)
  eq(w:count('stage'), 1)
  eq(w:count('own-check'), 0)
  eq(#w.installs, 0)
  assert(w.ctl == nil and w:unlocked())
  contains(w:output(), 'stage')
  contains(w:reportText(), 'stage')
  eq(#state.unfinished(w.stateDir), 0)

  w = newWorld()
  w.stage = function() return false, 'make: *** failed', 2 end
  eq(w:go(), 1)
  contains(w:output(), 'make: *** failed')
  eq(#w.installs, 0)

  w = newWorld()
  w.stage = function(self)
    self:event('stage')
    sh('mkdir', '-p', self.keep)
    write(self.keep .. '/COMMIT', COMMIT .. '\n')
    return true, '', 0
  end
  eq(w:go(), 1)
  eq(w:count('own-check'), 0)
  eq(#w.installs, 0)
  contains(w:output(), 'demo.lua')

  w = newWorld({clients = '{"a":"own","b":"extra"'})
  eq(w:go(), 1)
  eq(w:count('server-ok'), 0)
  eq(w:count('own-check'), 0)
  eq(#w.installs, 0)
  assert(w.ctl == nil)

  w = newWorld({clients = '{"a":"extra"}'})
  eq(w:go(), 1)
  eq(#w.installs, 0)
  assert(w.ctl == nil)

  w = newWorld()
  w.stage = function(self)
    self:event('stage')
    sh('mkdir', '-p', self.keep)
    write(self.keep .. '/demo.lua', 'return {}\n')
    return true, '', 0
  end
  eq(w:go(), 1)
  eq(#w.installs, 0)
  contains(w:output(), 'COMMIT')
end

local function managedServerTests()
  local function setup()
    local w = newWorld{managedServer = true}
    return w, 'systemctl-stop:' .. w.serverUnit
  end

  local w, stop = setup()
  local stage = w.stage
  w.stage = function(self, argv, limit)
    stage(self, argv, limit)
    error('conductor interrupted just after the server started')
  end
  eq(w:go(), 1)
  eq(w:count('stage'), 1, 'managed stage was reached')
  eq(w:count(stop), 0)
  eq(#state.unfinished(w.stateDir), 1)
  eq(w:go({'--recover', w.run}), 0)
  eq(w:count(stop), 1, 'recovery stops the claimed server before finishing the journal')
  eq(w:go({'--recover', w.run}), 0)
  eq(w:count(stop), 1, 'second recovery has no server left to stop')

  w, stop = setup()
  stage = w.stage
  w.stage = function(self, argv, limit)
    stage(self, argv, limit)
    return false, 'stage failed after starting the unit', 2
  end
  eq(w:go(), 1)
  eq(w:count(stop), 1, 'early stage failure stops the owned server')
  eq(#state.unfinished(w.stateDir), 0)
  eq(#w.installs, 0)

  w, stop = setup()
  w.badServerBinding = ''
  stage = w.stage
  w.stage = function(self, argv, limit)
    stage(self, argv, limit)
    return false, 'stage failed after starting a unit without BindsTo', 2
  end
  eq(w:go(), 1)
  eq(w:count(stop), 1, 'a matching ownership claim authorizes cleanup after an incorrect stage')
  eq(#state.unfinished(w.stateDir), 0)

  w, stop = setup()
  w.badServerBinding = 'another-conductor.service'
  stage = w.stage
  w.stage = function(self, argv, limit)
    stage(self, argv, limit)
    error('conductor interrupted after starting a unit bound to another service')
  end
  eq(w:go(), 1)
  eq(w:go({'--recover', w.run}), 0)
  eq(w:count(stop), 1, 'recovery stops an owned unit despite the incorrect BindsTo')
  eq(#state.unfinished(w.stateDir), 0)

  for _, status in ipairs({'active', 'deactivating', 'unknown'}) do
    w, stop = setup()
    w.afterStopState = status
    stage = w.stage
    w.stage = function(self, argv, limit)
      stage(self, argv, limit)
      return false, 'stage failed after starting the unit', 2
    end
    eq(w:go(), 1)
    eq(w:count(stop), 1)
    eq(#state.unfinished(w.stateDir), 1, 'cleanup must retain the claim with post-stop status ' .. status)
    w.afterStopState = nil
    eq(w:go({'--recover', w.run}), 0)
    eq(w:count(stop), 2)
    eq(#state.unfinished(w.stateDir), 0)
  end

  w, stop = setup()
  w.unitState = 'failed'
  w.failServerStop = true
  eq(w:go(), 1)
  eq(w:count(stop), 1)
  eq(#state.unfinished(w.stateDir), 1, 'failed stop leaves the managed claim available for recovery')
  w.failServerStop = false
  eq(w:go({'--recover', w.run}), 0)
  eq(w:count(stop), 2)
  eq(w:count('reset-failed:' .. w.serverUnit), 1)

  w, stop = setup()
  w.unitState, w.replaceAfterStop = 'failed', true
  eq(w:go(), 1)
  eq(w:count(stop), 1)
  eq(w:count('reset-failed:' .. w.serverUnit), 0, 'replacement must be rechecked before reset-failed')

  for _, invalid in ipairs({'wildcard', 'missing UDP', 'foreign PID', 'foreign unit', 'bad binding'}) do
    w, stop = setup()
    stage = w.stage
    w.stage = function(self, argv, limit)
      local ok, text, code = stage(self, argv, limit)
      if invalid == 'foreign unit' then
        self.foreign = true
      elseif invalid == 'bad binding' then
        self.badServerBinding = 'another-conductor.service'
      else
        self.socket = invalid
      end
      return ok, text, code
    end
    eq(w:go(), 1, invalid)
    eq(w:count('primary-prepare'), 0, invalid .. ' prevents a join')
    eq(w:count(stop), invalid == 'foreign unit' and 0 or 1, invalid .. ' stops only an owned server')
  end

  w, stop = setup()
  w.foreign = true
  eq(w:go(), 1)
  eq(w:count('stage'), 0, 'an occupied name is refused before staging')
  eq(w:count(stop), 0, 'refusal leaves the foreign unit running')

  w, stop = setup()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'managed server allows the suite to complete')
  eq(w:count(stop), 1)
  eq(w:count('start:you'), 1)
  eq(w.ctlOpts.serverClaim.name, w.serverUnit, 'client ownership checks retain the claim through join')

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'caller-provided server still allows the suite')
  eq(w:count('systemctl-stop:test-server'), 0, 'caller-provided server is not stopped')
  for _, entry in ipairs(assert(state.open(w.stateDir, w.run)):records()) do
    assert(entry.kind ~= 'unit' or entry.value ~= 'test-server', 'caller-provided server is not journalled for cleanup')
  end

  w, stop = setup()
  local st = state.new(w.stateDir, w.run)
  st:record('unit', w.serverUnit)
  eq(w:go({'--recover', w.run}), 0)
  eq(w:count(stop), 0, 'a bare managed server name does not authorize recovery')
end

local function gateTests()
  local delayed = newWorld()
  delayed.serverUnreadyChecks = 3
  delayed.ownCheckFails = true
  eq(delayed:go(), 1)
  eq(delayed:count('own-check'), 1, 'proceed once the server is ready')
  eq(delayed:count('server-ok'), 4)
  eq(delayed.time, 1.5, 'poll at half-second intervals without a final sleep')

  for _, mode in ipairs({'suite', 'game'}) do
    local w = newWorld({mode = mode})
    w.serverOk = false
    eq(w:go(), 1)
    assert(w:count('server-ok') >= 2, 'retry an unavailable server')
    eq(w.time, 60, 'stop polling after the server wait budget')
    contains(w:output(), 'the test server unit test-server does not own active loopback TCP and UDP listeners on port 30814 after waiting 60 s')
    eq(w:count('own-check'), 0, mode .. ' own-check')
    eq(#w.installs, 0)
    assert(w.ctl == nil, 'no client action for an unavailable server')
    assert(w:unlocked())
    eq(#state.unfinished(w.stateDir), 0)
  end
  local deadline = newWorld()
  deadline.stageCost = 899.25
  deadline.serverOk = false
  eq(deadline:go(), 1)
  eq(deadline:count('server-ok'), 2)
  eq(deadline.time, 900, 'cap the last sleep at the startup deadline')
  eq(deadline:count('own-check'), 0)
  contains(deadline:output(), 'startup deadline')

  local w = newWorld()
  w.ownCheckFails = true
  eq(w:go(), 1)
  eq(#w.installs, 0)
  assert(w.ctl == nil)
  contains(w:output(), 'own game closed')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.checks.slot1 = false
  eq(w:go(), 1)
  eq(#w.installs, 0, 'no install before every extra passed its check')
  assert(w.ctl == nil)
end

local function runTests()
  local w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
  w.ctl = nil
  w:at(2, function(self, ctl)
    self.joined.driver, self.joined.guest = true, true
    self:status('driver', {phase = 'joined', session = true, fps = 41.26})
  end)
  w:at(5, function(self)
    self:putMeta('driver', {driver = {'a'}, guest = {'b'}}, 100)
    self:putMeta('guest', {driver = {'a'}, guest = {'b'}}, 100)
  end)
  w:at(6, function(self) self:putLines('driver', {{at = 6, kind = 'note', name = 'first tied'}}) end)
  w:at(7, function(self) self:putLines('guest', {{at = 6, kind = 'note', name = 'middle tied'}}) end)
  w:at(8, function(self) self:putLines('driver', {{at = 6, kind = 'note', name = 'last tied'}}) end)
  w:at(10, function(self)
    self:putLines('guest', {{at = 10.1, kind = 'pass', name = 'b'}, {at = 10.4, kind = 'note', name = 'late note'}})
    self:putLines('driver', {{at = 10.2, kind = 'pass', name = 'a'}, {at = 10.3, kind = 'summary', name = 'Summary: 1 PASS'}})
  end)
  w:at(11, function(self)
    self:putOutcome('guest', 'completed')
    self:putOutcome('driver', 'completed')
  end)
  eq(w:go(), 0)
  local text = w:reportText()
  local guestTag, driverTag = '[guest/' .. w.run .. '-guest-1]', '[driver/' .. w.run .. '-driver-1]'
  contains(text, guestTag)
  contains(text, driverTag)
  contains(text, COMMIT)
  assert(text:find('first tied', 1, true) < text:find('middle tied', 1, true))
  assert(text:find('middle tied', 1, true) < text:find('last tied', 1, true), 'preserve observed order at equal timestamps')
  contains(text, '41.3')
  assert(text:find('PASS b', 1, true) < text:find('PASS a', 1, true), 'lines are ordered by at across roles')
  assert(text:find('late note', 1, true) > text:find('PASS a', 1, true))
  local order = {'primary-preflight', 'stage', 'server-ok', 'primary-prepare', 'own-check', 'create:slot1', 'check:slot1', 'install:own', 'install:slot1', 'start:driver', 'start:guest'}
  local last = 0
  for _, name in ipairs(order) do
    local i = w:index(name)
    assert(i and i > last, 'event order: ' .. name)
    last = i
  end
  eq(w.installs[1].suites, w.keep)
  eq(w.installs[1].root, w.ownRoot)
  eq(w.installs[2].root, w.clientsHome .. '/slot1/current')
  eq(w.ctlOpts.suite, 'demo')
  eq(w.ctlOpts.run, w.run)
  eq(w.ctlOpts.invocation, w.run)
  eq(w.ctlOpts.serverPort, 30814)
  eq(w.ctlOpts.serverUnit, 'test-server')
  eq(w.ctlOpts.serverLog, w.serverLog)
  eq(w.ctlOpts.clientsBin, w.clientsBin)
  eq(w.ctlOpts.dir, w.report)
  eq(w.ctlOpts.ownRoot, w.ownRoot)
  eq(w.ctlOpts.clientsHome, w.clientsHome)
  eq(#w.stops, 1)
  eq(w.stops[1], 'slot1')
  for _, role in ipairs({'driver', 'guest'}) do
    assert(not exists(w:protocol(role) .. '/join.json'), role .. ' join request removed')
    assert(not exists(w:protocol(role) .. '/mailbox.json'), role .. ' mailbox removed')
  end
  assert(w:unlocked())
  eq(#state.unfinished(w.stateDir), 0)
  assert(assert(state.open(w.stateDir, w.run)):isFinished())
  local saved = assert(state.open(w.stateDir, w.run)):records()
  eq(saved[1].kind, 'run')
  eq(saved[1].value.report, w.report)
  eq(saved[1].value.suite, 'demo')
  eq(w.limits[1] or 900, 900)

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  eq(w.ctlOpts.roles[1].role, 'you')
  contains(w:reportText(), '[you/' .. w.run .. '-you-1]')

  w = newWorld()
  w:at(3, function(self)
    self:putMeta('you', {you = {'a'}}, 100)
    self:putOutcome('you', 'stopped')
  end)
  eq(w:go(), 1, 'stopped before the first check')
  contains(w:reportText(), 'stopped')

  w = newWorld()
  w:at(3, function(self) self:finish('you', {{at = 3, kind = 'fail', name = 'a', detail = 'bad'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a failing check')
  contains(w:reportText(), 'FAIL a: bad')

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'fail', name = 'a', detail = 'first'}}) end)
  w:at(5, function(self) self:restart('you') end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a FAIL in a restarted launch')
  local text2 = w:reportText()
  contains(text2, 'restarted')
  contains(text2, 'FAIL a: first')
  contains(text2, 'PASS a')

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'note', name = 'first launch'}}) end)
  w:at(5, function(self) self:restart('you') end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'restarted then completed')
  local text3 = w:reportText()
  contains(text3, 'first launch')
  contains(text3, '[you/' .. w.run .. '-you-2] PASS a')
  eq(w:count('start:you'), 1)

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}}) end)
  w:at(5, function(self) self:ended('you') end)
  eq(w:go(), 1, 'ended')
  contains(w:reportText(), 'ended')
  contains(w:output(), 'game process ended')

  w = newWorld()
  w:at(3, function(self)
    self:finish('you', {{at = 3, kind = 'pass', name = 'a'}}, {you = {'a'}})
    self:ended('you')
  end)
  eq(w:go(), 0, 'a game that completed and then exited is not ended')
  absent(w:reportText(), 'ended')
  contains(w:reportText(), 'completed')

  w = newWorld()
  w:at(3, function(self) self:finish('you', {{at = 3, kind = 'note', name = 'a', detail = 'only a note'}}, {you = {'a'}}, 2000) end)
  eq(w:go(), 1, 'a required check with only a note')
  contains(w:reportText(), 'you: a')

  w = newWorld()
  w:at(10, function(self) self:putMeta('you', {you = {'a'}}, 2000) end)
  eq(w:go(), 1)
  assert(w.time >= 2609 and w.time <= 2650, 'deadline uses the published timeout sum: ' .. w.time)
  contains(w:reportText(), 'deadline')

  w = newWorld()
  eq(w:go(), 1)
  assert(w.time >= 900 and w.time <= 940, 'startup deadline is 900 s: ' .. w.time)
  eq(#state.unfinished(w.stateDir), 0)
  assert(not exists(w:protocol('you') .. '/mailbox.json'))

  w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
  w:at(2, function(self)
    self:putMeta('driver', {driver = {'a'}}, 100)
    self:putLines('driver', {{at = 2, kind = 'pass', name = 'a'}})
    self:putOutcome('driver', 'completed')
    local old = {invocation = 'older-invocation'}
    self:putMeta('guest', {guest = {'b'}}, 100, old)
    self:putLines('guest', {{at = 2, kind = 'pass', name = 'stale check'}}, old)
    self:putOutcome('guest', 'completed', old)
    local other = {launch = 'another-launch'}
    self:putLines('guest', {{at = 2, kind = 'pass', name = 'foreign launch'}}, other)
    self:putOutcome('guest', 'completed', other)
  end)
  eq(w:go(), 1, 'old records from another invocation do not count')
  absent(w:reportText(), 'stale check')
  absent(w:reportText(), 'foreign launch')
  local failedAt
  for i, line in ipairs(w.out) do
    if line:find('deadline exceeded', 1, true) then failedAt = w.outTimes[i]; break end
  end
  assert(failedAt and failedAt >= 700 and failedAt <= 710,
    'waited for the current outcome until the budget of the started part ran out: ' .. tostring(failedAt))
end

local function archivedStopTests()
  for _, reason in ipairs({'abort','cleanup','unloaded'}) do
    local w = newWorld({clients='{"driver":"own","guest":"extra"}'})
    w:at(3,function(self)
      self:putMeta('guest',{},100)
      self:putOutcome('guest','stopped',{reason=reason})
      self:restart('guest') -- The next poll sees the replacement. Only the archive has the stop.
    end)
    w:at(7,function(self)
      for _,role in ipairs({'driver','guest'}) do
        self:finish(role,{{at=7,kind='pass',name=role}},{driver={'driver'},guest={'guest'}})
      end
    end)
    local healthy = reason == 'unloaded'
    eq(w:go(), healthy and 0 or 1)
    contains(w:reportText(),healthy and 'Result: PASS' or 'Result: FAIL')
    contains(w:reportText(),healthy and 'restarted' or 'stopped')
  end
end

local function archivedTieTests()
  local w = newWorld({clients='{"a":"own","b":"extra"}'})
  local function line(world,role,name)
    world:putLines(role,{{at=2,kind='note',name=name}})
  end
  w:at(2,function(self) line(self,'a','A1') end)
  w:at(3,function(self) line(self,'b','B1') end)
  w:at(4,function(self) line(self,'a','A2') end)
  w:at(5,function(self)
    self:putLines('b',{{at=2,kind='note'},{at=2,kind='note'}},{invocation='another-run'})
    line(self,'b','B4')
    self:restart('b')
    line(self,'a','pending_third_line')
    self:putLines('a',{{at=2,kind='note'}},{invocation='another-run'})
    line(self,'a','A5')
    local launch = self:launch('a')
    self.lineBuffers[launch] = self.lineBuffers[launch]:gsub('pending_third_line','A3',1)
    write(self:protocol('a') .. '/demo.lines.jsonl',self.lineBuffers[launch])
    self:restart('a')
  end)
  w:at(8,function(self)
    for _,role in ipairs({'a','b'}) do
      self:finish(role,{{at=8,kind='pass',name=role}},{a={'a'},b={'b'}})
    end
  end)
  eq(w:go(),0)
  local text,offset = w:reportText(),1
  for _, name in ipairs({'A1','B1','A2','A3','A5','B4'}) do
    offset = assert(text:find('NOTE ' .. name,offset,true),'tied row missing or out of order: ' .. name)
  end
end

local function progressTests()
  local w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'visible'}}, {you = {'visible'}}) end)
  eq(w:go(), 0)
  contains(w:output(), 'visible')
  contains(w:output(), w.report .. '/report.txt')
end

local function gameTests()
  local w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self.joined.you = true
    self:status('you', {phase = 'joined', session = true})
  end)
  local answers = {}
  w.curl = function(self, argv)
    local body, url, maxTime
    for i, v in ipairs(argv) do
      if v == '--data' or v == '--data-raw' or v == '-d' then body = argv[i + 1] end
      if v == '--max-time' then maxTime = argv[i + 1] end
    end
    url = argv[#argv]
    eq(url, 'http://127.0.0.1:29292/mcp')
    eq(maxTime, '5')
    local request = assert(json.decode(body))
    eq(request.jsonrpc, '2.0')
    eq(request.method, 'tools/call')
    eq(request.params.name, 'run_lua')
    eq(request.params.arguments.code, 'return arcadePlaytestKit.identity().launch')
    local launch = self:launch('you')
    local text = self.time < 20 and 'another-launch' or launch
    answers[#answers + 1] = text
    return true, json.encode({jsonrpc = '2.0', id = request.id, result = {content = {{type = 'text', text = text}}, isError = false}}), 0
  end
  eq(w:go(), 0)
  assert(#answers >= 2 and w.time >= 20 and w.time < 24, 'only this launch counts: ' .. w.time)
  eq(w:count('install:own'), 1)
  eq(w.installs[1].suites, nil)
  eq(w.ctlOpts.suite, nil)
  eq(#w.ctlOpts.roles, 1)
  eq(w.ctlOpts.roles[1].role, 'you')
  eq(w.ctlOpts.dir, w.checkout .. '/.playtest/' .. w.run)
  eq(w:count('stop:slot1'), 0)
  local handoff = assert(json.decode(assert(read(w:protocol('you') .. '/mailbox.json'))))
  eq(handoff.handoff, true)
  eq(handoff.over, false)
  eq(handoff.leaveNow, false)
  eq(handoff.run, w.run)
  eq(handoff.launch, w:launch('you'))
  assert(handoff.heartbeat >= w.epoch + 20, 'the handoff mailbox carries a fresh heartbeat')
  assert(not exists(w:protocol('you') .. '/join.json'))
  local last = w.published.you[#w.published.you]
  assert(last.time < w.time and not last.over, 'no over was published before the handoff')
  assert(exists(w.checkout .. '/.playtest/' .. w.run .. '/report.txt'))
  assert(w:unlocked())

  w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self.joined.you = true
    self:status('you', {phase = 'joined', session = true})
  end)
  w.curl = function(self)
    return true, json.encode({jsonrpc = '2.0', id = 1, result = {content = {{type = 'text', text = 'error: no extension'}}, isError = true}}), 0
  end
  eq(w:go(), 1)
  assert(w.time >= 900)
  contains(w:output(), 'joined')

  w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self:status('you', {phase = 'firstDrive', session = false,
      detail = 'Complete or skip BeamNG First Drive in the playtest window.'})
  end)
  w:at(3, function(self) self:status('you', {phase = 'waitGo', session = false}) end)
  eq(w:go(), 1)
  contains(w:output(), 'Complete or skip BeamNG First Drive in the playtest window.')
  contains(w:output(), 'waitGo')
  eq(w:count('curl'), 0, 'no identity check before the client has joined')

  w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self.joined.you = true
    self:status('you', {phase = 'joined', session = true})
  end)
  w.curl = function(self) return true, 'not json at all', 0 end
  eq(w:go(), 1, 'garbage and empty answers never count')

  w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self.joined.you = true
    self:status('you', {phase = 'joined', session = true})
  end)
  w.curl = function() return true, json.encode({jsonrpc = '2.0', id = 1, result = {content = {{type = 'text', text = 'x'}}, isError = false}}), 0 end
  w.script = nil
  w:at(6, function(self, ctl)
    ctl.failed = 'you: second port ownership failed on port 4445'
    ctl.over = true
    ctl.clients.you.leaveNow = true
  end)
  w:at(11, function(self) self:status('you', {phase = 'left', session = false}) end)
  eq(w:go(), 1)
  assert(w.time >= 11 and w.time < 16, 'waits for the session to end, not for the full window: ' .. w.time)
  local list, leaving = w.published.you, 0
  for _, item in ipairs(list) do
    if item.leaveNow and item.session == true then leaving = leaving + 1 end
  end
  assert(leaving >= 8, 'leaveNow published repeatedly while the session lasts: ' .. leaving)
  assert(list[#list].leaveNow == true and list[#list].session == false)
  assert(not exists(w:protocol('you') .. '/mailbox.json') and not exists(w:protocol('you') .. '/join.json'))
  contains(w:output(), 'second port ownership failed')

  w = newWorld({mode = 'game'})
  w:at(2, function(self, ctl)
    ctl.failed = 'you: second port ownership failed on port 4445'
    ctl.over = true
    ctl.clients.you.leaveNow = true
  end)
  w:at(2, function(self) self:status('you', {phase = 'joined', session = true}) end)
  eq(w:go(), 1)
  assert(w.time >= 32 and w.time < 36, 'gives up after 30 s: ' .. w.time)
  assert(not exists(w:protocol('you') .. '/mailbox.json'))
end

local function ownerDeadlineTests()
  local w = newWorld({clients = '{"a":"own","b":"extra"}'})
  local started, elapsed
  w.onStart = function(self, ctl, c)
    if c.role == 'a' then
      started = self.time
      c.job = {pid = 4242, command = 'own-start', path = self.dir .. '/job.log', startedMono = started}
    else
      self.time = self.time + 11
    end
  end
  w.onKill = function(self, argv)
    elapsed = self.time - started
    eq(argv[2], '-s')
    eq(argv[3], 'KILL')
    eq(argv[4], '--')
    eq(argv[5], '-4242')
    self.ctl.clients.a.job = nil
    self.ctl.failed = 'you: own-start failed: killed'
    self.ctl.over = true
  end
  eq(w:go(), 1)
  eq(w:count('kill'), 1)
  assert(elapsed >= 290 and elapsed < 300, 'hung own-start killed at its limit: ' .. elapsed)
  contains(w:output(), 'own-start failed')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w:at(2, function(self, ctl)
    ctl.clients.b.pending = {id = 'b-1', kind = 'leave'}
    ctl.clients.b.leaveNow = true
  end)
  w:at(110, function(self)
    self:finish('a', {{at = 110, kind = 'pass', name = 'x'}}, {a = {'x'}})
    self:finish('b', {{at = 110, kind = 'pass', name = 'y'}}, {b = {'y'}})
  end)
  local failedAt
  w:at(50, function(self, ctl) assert(ctl.clients.b.pending, 'still pending at 50 s') end)
  w.script = function(self, ctl)
    if not failedAt and ctl.requests['b-1'] then failedAt = self.time end
  end
  eq(w:go(), 0)
  assert(failedAt and failedAt >= 59 and failedAt < 100, 'leave for a client that is not joined expires: ' .. tostring(failedAt))
  eq(w.ctl.requests['b-1'].state, 'failed')
  assert(w.ctl.requests['b-1'].error:find('timed out', 1, true))
  eq(w.ctl.clients.b.pending, nil)
  eq(w.ctl.clients.b.leaveNow, false)

  w = newWorld()
  w:at(2, function(self, ctl) ctl.clients.you.pending = {id = 'y-1', kind = 'rejoin'} end)
  eq(w:go(), 1)
  assert(w.time >= 300 and w.time < 350, 'a stuck rejoin fails the run: ' .. w.time)
  eq(w.ctl.requests['y-1'].state, 'failed')
  contains(w:output(), 'timed out')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.tickError = 3
  eq(w:go(), 1)
  contains(w:output(), 'boom')
  assert(not exists(w:protocol('a') .. '/mailbox.json') and not exists(w:protocol('b') .. '/mailbox.json'))
  eq(#w.stops, 1)
  eq(#state.unfinished(w.stateDir), 0)
  assert(w:unlocked())
  contains(w:reportText(), 'boom')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.tickError, w.tickErrorAlways = 3, true
  eq(w:go(), 1)
  assert(not exists(w:protocol('a') .. '/mailbox.json'))
  assert(not exists(w:protocol('b') .. '/join.json'))
  eq(#w.stops, 1)
  eq(#state.unfinished(w.stateDir), 0)
  assert(w.time < 200, 'cleanup stays bounded when every tick fails: ' .. w.time)
end

local function logTests()
  local w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
  w.launcherOffset = 4
  w.onStart = function(self, ctl, c)
    if c.role == 'driver' then
      write(self.ownRoot .. '/beamng.log', 'old game line\nI|arcade-kit|launch ' .. c.launch .. '\nmine\n')
      write(self.ownLauncherLog, 'old\nthis launch\n')
    end
  end
  w:at(5, function(self) self:restart('guest') end)
  w:at(6, function(self)
    write(self.clientsHome .. '/slot1/current/beamng.log', 'guest second game log\n')
    write(self.clientsHome .. '/slot1/launcher/Launcher.log', 'guest second launcher log\n')
    self:finish('driver', {{at = 6, kind = 'pass', name = 'a'}}, {driver = {'a'}})
    self:finish('guest', {{at = 6.1, kind = 'pass', name = 'b'}}, {guest = {'b'}})
  end)
  eq(w:go(), 0)
  local first, second = w.run .. '-guest-1', w.run .. '-guest-2'
  local logs = w.report .. '/logs/'
  eq(read(logs .. 'guest-' .. first .. '/beamng.log'), 'final game line ' .. first .. '\n')
  eq(read(logs .. 'guest-' .. first .. '/Launcher.log'), 'final launcher line ' .. first .. '\n')
  eq(read(logs .. 'guest-' .. second .. '/beamng.log'), 'guest second game log\n')
  eq(read(logs .. 'guest-' .. second .. '/Launcher.log'), 'guest second launcher log\n')
  local own = w.run .. '-driver-1'
  eq(read(logs .. 'driver-' .. own .. '/beamng.log'), 'I|arcade-kit|launch ' .. own .. '\nmine\n')
  eq(read(logs .. 'driver-' .. own .. '/Launcher.log'), 'this launch\n')
  eq(read(w.ownRoot .. '/beamng.log'):sub(1, 3), 'old', 'the maintainer log is only read')

  w = newWorld()
  w.launcherOffset = 100
  w.onStart = function(self, ctl, c)
    write(self.ownRoot .. '/beamng.log', 'I|arcade-kit|launch ' .. c.launch .. '\n')
    write(self.ownLauncherLog, 'rewritten\nlauncher\n')
  end
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  eq(read(w.report .. '/logs/you-' .. w.run .. '-you-1/Launcher.log'), 'rewritten\nlauncher\n',
    'a launcher log shorter than the recorded offset is copied from its start')
end

local function shotThroughMain()
  local w = newWorld()
  w:at(2, function(self)
    local c = self.ctl.clients.you
    local capture = c.root .. '/screenshots/arcade-playtest/' .. self.run
    sh('mkdir', '-p', capture)
    write(capture .. '/' .. c.launch .. '-1.png', 'FIRST')
    write(capture .. '/' .. c.launch .. '-2.png', 'SECOND')
    write(capture .. '/unlisted.png', 'KEEP')
    local rel = 'screenshots/arcade-playtest/' .. self.run .. '/' .. c.launch
    self:finish('you', {
      {at = 2, kind = 'look', name = 'hud', detail = 'is the HUD visible?', shot = rel .. '-1.png'},
      {at = 2.1, kind = 'look', name = 'hud', detail = 'is the HUD still visible?', shot = rel .. '-2.png'},
    }, {})
  end)
  eq(w:go(), 0, 'LOOK lines do not change the exit status')
  local launch = w.run .. '-you-1'
  eq(read(w.report .. '/shots/you-' .. launch .. '-1.png'), 'FIRST')
  eq(read(w.report .. '/shots/you-' .. launch .. '-2.png'), 'SECOND')
  eq(read(w.ownRoot .. '/screenshots/arcade-playtest/' .. w.run .. '/unlisted.png'), 'KEEP')
  assert(not exists(w.ownRoot .. '/screenshots/arcade-playtest/' .. w.run .. '/' .. launch .. '-1.png'))
  local text = w:reportText()
  contains(text, 'For the maintainer to skim:')
  contains(text, 'not reviewed')
  contains(text, 'is the HUD still visible?')
end

local function recoveryTests()
  local function journalled(w, run, opts)
    opts = opts or {}
    local rdir = opts.report or w.dir .. '/recovered-report'
    local rootA, rootB = w.dir .. '/own', w.dir .. '/clients/slot1/current'
    local pA, pB = rootA .. '/settings/arcade-playtest', rootB .. '/settings/arcade-playtest'
    sh('mkdir', '-p', pA, pB, w.dir .. '/old-launch-dir')
    local ours = function(launch) return json.encode({run = run, launch = launch}) end
    write(pA .. '/join.json', ours(run .. '-driver-1'))
    write(pA .. '/mailbox.json', ours(run .. '-driver-1'))
    write(pB .. '/join.json', ours(run .. '-guest-1'))
    write(pB .. '/mailbox.json', ours(run .. '-guest-1'))
    write(w.dir .. '/keepme.txt', 'must survive')
    local line = function(role, launch, name, kind, at)
      return json.encode({run = run, launch = launch, invocation = run, at = w.epoch + at, kind = kind, name = name}) .. '\n'
    end
    write(pA .. '/demo.lines.jsonl', line('driver', run .. '-driver-1', 'before the kill', 'pass', 1))
    write(w.dir .. '/old-launch-dir/demo.lines.jsonl', line('guest', run .. '-guest-1', 'archived line', 'fail', 2))
    local st = state.new(w.stateDir, run)
    st:record('run', {mode = 'suite', suite = 'demo', report = rdir, keep = w.keep, checkout = w.checkout})
    st:record('run', {commit = COMMIT})
    st:record('unit', 'arcade-playtest-' .. run .. '-slot1-game.service')
    st:record('unit', 'arcade-playtest-' .. run .. '-slot1-launcher.service')
    st:record('client', {role = 'driver', name = 'own', launch = run .. '-driver-1', dir = w.dir .. '/d1', root = rootA})
    st:record('client', {role = 'guest', name = 'slot1', launch = run .. '-guest-1', dir = w.dir .. '/old-launch-dir', root = rootB})
    st:record('client', {role = 'guest', launch = run .. '-guest-1', dir = w.dir .. '/old-launch-dir', outcome = 'restarted'})
    for _, p in ipairs({pA, pB}) do
      for _, name in ipairs({'/join.json', '/mailbox.json'}) do
        st:record('file', p .. name)
        st:record('created', p .. name)
      end
    end
    st:record('created', w.dir .. '/keepme.txt')
    return st, rdir, pA, pB
  end

  local w = newWorld()
  journalled(w, 'earlier-run')
  w.script = nil
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  local stopGame, stage = w:index('systemctl-stop:arcade-playtest-earlier-run-slot1-game.service'), w:index('stage')
  assert(stopGame and stage and stopGame < stage, 'an earlier unfinished run is recovered before staging')
  assert(w:index('systemctl-stop:arcade-playtest-earlier-run-slot1-launcher.service'))
  assert(assert(state.open(w.stateDir, 'earlier-run')):isFinished())
  local interrupted = read(w.dir .. '/recovered-report/report.txt')
  contains(interrupted, 'interrupted')
  contains(interrupted, 'before the kill')
  contains(interrupted, 'archived line')
  contains(interrupted, '[guest/earlier-run-guest-1]')
  contains(interrupted, COMMIT)
  eq(read(w.dir .. '/keepme.txt'), 'must survive', 'only join and mailbox files are removed')

  w = newWorld()
  local _, rdir, pA, pB = journalled(w, 'solo')
  eq(w:go({'--recover', 'solo'}), 0)
  assert(not exists(pA .. '/join.json') and not exists(pA .. '/mailbox.json'))
  assert(not exists(pB .. '/join.json') and not exists(pB .. '/mailbox.json'))
  eq(w:count('systemctl-stop:arcade-playtest-solo-slot1-game.service'), 1)
  eq(w:count('systemctl-stop:arcade-playtest-solo-slot1-launcher.service'), 1)
  contains(read(rdir .. '/report.txt'), 'interrupted')
  assert(assert(state.open(w.stateDir, 'solo')):isFinished())
  eq(w:count('stage'), 0)
  local before = #w.events
  eq(w:go({'--recover', 'solo'}), 0)
  eq(#w.events, before, 'a finished run is left alone')
  eq(w:go({'--recover', 'never-existed'}), 0)
  eq(#w.events, before, 'no state file, no action')
  assert(w:unlocked())

  w = newWorld()
  local _, rdir2, qA, qB = journalled(w, 'live')
  local held = assert(main.lock(w.lockPath))
  eq(w:go({'--recover', 'live'}), 0)
  eq(#w.events, 0, 'recovery next to an active run changes nothing')
  assert(exists(qA .. '/join.json') and exists(qA .. '/mailbox.json') and exists(qB .. '/mailbox.json'))
  assert(not assert(state.open(w.stateDir, 'live')):isFinished())
  assert(not exists(rdir2 .. '/report.txt'))
  main.unlock(held)
  eq(w:go({'--recover'}), 1)
end

local function reportTests()
  local function make(name, declared)
    local dir = tmp .. '/report-' .. name
    local rep = report.new{dir = dir, suite = 'demo', commit = COMMIT, roles = declared or {{role = 'a'}, {role = 'b'}}}
    return rep, dir
  end
  local function rec(kind, name, at, extra)
    local r = {kind = kind, name = name, at = 1800000000 + at, run = 'r', invocation = 'i'}
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
  end
  local meta = {required = {a = {'x'}, b = {'y'}}, timeoutSum = 10}
  local function code(rep) return (rep:exitCode()) end

  local rep = make('pass')
  rep:addLaunch('a', 'L-a-1', {rec('pass', 'x', 1)}, 'completed', meta, nil, true)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'completed', meta, nil, true)
  eq(code(rep), 0)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'stopped', meta, nil, true)
  eq(code(rep), 1, 'stopped')
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, nil, meta, nil, true)
  eq(code(rep), 1, 'a missing outcome')
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'ended', meta, nil, true)
  eq(code(rep), 1, 'ended')

  rep = make('two')
  rep:addLaunch('a', 'L-a-1', {rec('pass', 'x', 1)}, 'completed', meta, nil, true)
  eq(code(rep), 1, 'a declared role that never ran')

  rep = make('earlier')
  rep:addLaunch('a', 'L-a-1', {rec('note', 'x', 1)}, 'stopped', meta, nil, true)
  rep:addLaunch('a', 'L-a-2', {rec('pass', 'x', 3)}, 'completed', meta, nil, true)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'completed', meta, nil, true)
  eq(code(rep), 1, 'an earlier launch must be completed or restarted')
  rep:addLaunch('a', 'L-a-1', {rec('note', 'x', 1)}, 'restarted', meta, nil, true)
  eq(code(rep), 0)
  rep:addLaunch('a', 'L-a-1', {rec('fail', 'z', 1)}, 'restarted', meta, nil, true)
  eq(code(rep), 1, 'a FAIL anywhere')
  rep:addLaunch('a', 'L-a-1', {rec('skip', 'z', 1), rec('look', 'l', 1)}, 'restarted', meta, nil, true)
  eq(code(rep), 0, 'SKIP and LOOK do not fail the run')

  rep = make('note')
  rep:addLaunch('a', 'L-a-1', {rec('note', 'x', 1)}, 'completed', meta, nil, true)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'completed', meta, nil, true)
  eq(code(rep), 1, 'a required check with only a note')
  local _, problems = rep:exitCode()
  assert(table.concat(problems, '\n'):find('a: x', 1, true))
  rep:addLaunch('a', 'L-a-1', {rec('note', 'x', 1)}, 'completed', nil, nil, true)
  eq(code(rep), 1, 'no published metadata for a completed launch')

  rep = make('failure')
  rep:addLaunch('a', 'L-a-1', {rec('pass', 'x', 1)}, 'completed', meta, nil, true)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'completed', meta, nil, true)
  rep:setFailure('second port ownership failed')
  eq(code(rep), 1)
  rep:write()
  contains(read(tmp .. '/report-failure/report.txt'), 'second port ownership failed')

  rep = make('interrupt')
  rep:addLaunch('a', 'L-a-1', {rec('pass', 'x', 1)}, 'completed', meta, nil, true)
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2)}, 'completed', meta, nil, true)
  rep:setInterrupted()
  eq(code(rep), 1)
  rep:write()
  contains(read(tmp .. '/report-interrupt/report.txt'), 'interrupted')

  rep = make('game', {{role = 'you'}})
  rep:addLaunch('you', 'L-you-1', {}, nil, nil, nil, true)
  rep:setGame{joined = true, matched = true, phase = 'joined'}
  eq(code(rep), 0)
  rep:setGame{joined = true, matched = false, phase = 'joined'}
  eq(code(rep), 1)
  rep:setGame{joined = false, matched = true, phase = 'waitGo'}
  eq(code(rep), 1)

  rep = make('text')
  rep:addLaunch('b', 'L-b-1', {rec('pass', 'y', 2), rec('look', 'screen', 4, {detail = 'is it red?', shot = 'x.png'})}, 'completed', meta, nil, true)
  rep:addLaunch('a', 'L-a-1', {rec('fail', 'x', 1, {detail = 'wrong'}), rec('summary', 'Summary: 0 PASS, 1 FAIL, 0 SKIP', 59.9996)}, 'completed', meta, nil, true)
  rep:fps(37.5)
  rep:write()
  local text = read(tmp .. '/report-text/report.txt')
  assert(text:find('[a/L-a-1] FAIL x: wrong', 1, true) < text:find('[b/L-b-1] PASS y', 1, true))
  contains(text, os.date('%H:%M:%S', 1800000060) .. '.000 [a/L-a-1] SUMMARY')
  contains(text, '37.5')
  contains(text, COMMIT)
  contains(text, 'a: 0 PASS, 1 FAIL, 0 SKIP, 0 LOOK')
  contains(text, 'b: 1 PASS, 0 FAIL, 0 SKIP, 1 LOOK')
  contains(text, 'overall: 1 PASS, 1 FAIL, 0 SKIP, 1 LOOK')
  contains(text, 'For the maintainer to skim:')
  contains(text, 'is it red?')
  contains(text, 'not reviewed')

  local logs = tmp .. '/report-logs-src'
  sh('mkdir', '-p', logs)
  write(logs .. '/beamng.log', 'game')
  write(logs .. '/Launcher.log', 'launcher')
  rep = make('logs')
  rep:addLaunch('a', 'L-a-1', {}, 'completed', meta, logs, true)
  eq(read(tmp .. '/report-logs/logs/a-L-a-1/beamng.log'), 'game')
  eq(read(tmp .. '/report-logs/logs/a-L-a-1/Launcher.log'), 'launcher')
end

local function shotTests()
  local function setup(name)
    local root = tmp .. '/shot-' .. name .. '/client'
    local capture = root .. '/screenshots/arcade-playtest/r1'
    local outside = tmp .. '/shot-' .. name .. '/outside'
    sh('mkdir', '-p', root, outside)
    local id = files.captureFolder(root, 'r1')
    write(outside .. '/secret.png', 'SECRET')
    local rep, dir = nil, tmp .. '/shot-' .. name .. '/report'
    rep = report.new{dir = dir, suite = 'demo', roles = {{role = 'a'}}}
    return rep, root, capture, outside, dir, id
  end
  local function look(name, shot, at)
    return {kind = 'look', name = name, detail = 'q', shot = shot, at = 1800000000 + (at or 1), run = 'r1', invocation = 'i'}
  end
  local rel = 'screenshots/arcade-playtest/r1/'

  local rep, root, capture, outside, dir, id = setup('plain')
  write(capture .. '/L-1.png', 'ONE')
  write(capture .. '/L-2.png', 'TWO')
  write(capture .. '/other.png', 'NOT LISTED')
  rep:addLaunch('a', 'L', {look('same', rel .. 'L-1.png', 1), look('same', rel .. 'L-2.png', 2)}, 'completed', {required = {}}, nil, true)
  local moved = rep:collectShots(root, 'r1', 'a', id)
  eq(moved, 2)
  eq(read(dir .. '/shots/a-L-1.png'), 'ONE')
  eq(read(dir .. '/shots/a-L-2.png'), 'TWO')
  assert(not exists(capture .. '/L-1.png') and not exists(capture .. '/L-2.png'))
  eq(read(capture .. '/other.png'), 'NOT LISTED')
  rep:write()
  contains(read(dir .. '/report.txt'), 'shots/a-L-1.png')

  rep, root, capture, outside, dir, id = setup('missing')
  rep:addLaunch('a', 'L', {look('pending', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  eq(rep:collectShots(root, 'r1', 'a', id), 0, 'a capture whose file is not there is never moved')
  rep:write()
  contains(read(dir .. '/report.txt'), 'no screenshot')

  rep, root, capture, outside, dir, id = setup('link')
  sh('ln', '-s', outside .. '/secret.png', capture .. '/L-1.png')
  rep:addLaunch('a', 'L', {look('linked', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  eq(rep:collectShots(root, 'r1', 'a', id), 0)
  eq(read(outside .. '/secret.png'), 'SECRET')
  assert(not exists(dir .. '/shots/a-L-1.png'))

  rep, root, capture, outside, dir, id = setup('escape')
  write(capture .. '/L-1.png', 'ONE')
  rep:addLaunch('a', 'L', {look('dots', rel .. '../../../../outside/secret.png'), look('abs', outside .. '/secret.png'),
    look('wrong run', 'screenshots/arcade-playtest/other/L-1.png')}, 'completed', {required = {}}, nil, true)
  eq(rep:collectShots(root, 'r1', 'a', id), 0)
  eq(read(outside .. '/secret.png'), 'SECRET')
  eq(read(capture .. '/L-1.png'), 'ONE')

  rep, root, capture, outside, dir, id = setup('shotslink')
  write(capture .. '/L-1.png', 'ONE')
  sh('mkdir', '-p', dir)
  sh('ln', '-s', outside, dir .. '/shots')
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  local result, reason = rep:collectShots(root, 'r1', 'a', id)
  assert(not result and reason, 'a symlinked shots folder is refused')
  eq(read(capture .. '/L-1.png'), 'ONE')
  local ok, listing = realSys.run({'find', outside, '-type', 'f'})
  eq(listing, outside .. '/secret.png\n')

  rep, root, capture, outside, dir, id = setup('reportlink')
  write(capture .. '/L-1.png', 'ONE')
  local linkedDir = tmp .. '/shot-reportlink/linked-report'
  sh('ln', '-s', outside, linkedDir)
  rep = report.new{dir = linkedDir, suite = 'demo', roles = {{role = 'a'}}}
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  result, reason = rep:collectShots(root, 'r1', 'a', id)
  assert(not result and reason, 'a symlinked report folder is refused')
  eq(read(capture .. '/L-1.png'), 'ONE')
  assert(not exists(outside .. '/shots/a-L-1.png'))

  rep, root, capture, outside, dir, id = setup('capturelink')
  sh('rm', '-rf', '--', capture)
  write(outside .. '/L-1.png', 'OUTSIDE')
  sh('ln', '-s', outside, capture)
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  result, reason = rep:collectShots(root, 'r1', 'a', id)
  assert(not result and reason, 'a capture folder resolving outside the client root is refused')
  eq(read(outside .. '/L-1.png'), 'OUTSIDE')
  assert(not exists(dir .. '/shots/a-L-1.png'))

  rep, root, capture, outside, dir, id = setup('roles')
  write(capture .. '/Lb-1.png', 'FOR B')
  rep:addLaunch('a', 'La', {look('x', rel .. 'Lb-1.png')}, 'completed', {required = {}}, nil, true)
  rep:addLaunch('b', 'Lb', {look('x', rel .. 'Lb-1.png')}, 'completed', {required = {}}, nil, true)
  eq(rep:collectShots(root, 'r1', 'b', id), 1)
  eq(read(dir .. '/shots/b-Lb-1.png'), 'FOR B')
  assert(not exists(dir .. '/shots/a-La-1.png'))
  rep, root, capture, outside, dir, id = setup('swapped')
  write(capture .. '/L-1.png', 'ONE')
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  sh('mv', capture, capture .. '.moved')
  sh('mkdir', capture)
  write(capture .. '/L-1.png', 'IMPOSTOR')
  result, reason = rep:collectShots(root, 'r1', 'a', id)
  assert(not result and reason:find('not the directory', 1, true), 'a swapped capture folder is refused: ' .. tostring(reason))
  eq(read(capture .. '/L-1.png'), 'IMPOSTOR')
  assert(not exists(dir .. '/shots/a-L-1.png'))

  rep, root, capture, outside, dir, id = setup('unrecorded')
  write(capture .. '/L-1.png', 'ONE')
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  result, reason = rep:collectShots(root, 'r1', 'a')
  assert(not result and reason, 'without a recorded capture folder nothing is collected')
  eq(read(capture .. '/L-1.png'), 'ONE')

  rep, root, capture, outside, dir, id = setup('emptied')
  write(capture .. '/L-1.png', 'ONE')
  rep:addLaunch('a', 'L', {look('x', rel .. 'L-1.png')}, 'completed', {required = {}}, nil, true)
  eq(rep:collectShots(root, 'r1', 'a', id), 1)
  assert(not exists(capture), 'an empty capture folder is removed after collecting')
  eq(read(dir .. '/shots/a-L-1.png'), 'ONE')
end

local function ownFileTests()
  local w = newWorld()
  local pa = w.ownRoot .. '/settings/arcade-playtest'
  sh('mkdir', '-p', pa)
  write(pa .. '/join.json', 'precious join')
  write(pa .. '/mailbox.json', 'precious box')
  w.refuse.you = true
  eq(w:go(), 1)
  contains(w:output(), 'unsafe own folder')
  eq(read(pa .. '/join.json'), 'precious join', 'a refused prepare leaves the existing request alone')
  eq(read(pa .. '/mailbox.json'), 'precious box')
  eq(#state.unfinished(w.stateDir), 0)

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  local created = {}
  for _, record in ipairs(assert(state.open(w.stateDir, w.run)):records()) do
    if record.kind == 'created' then created[record.value] = true end
  end
  assert(created[w:protocol('you') .. '/join.json'] and created[w:protocol('you') .. '/mailbox.json'],
    'creation is journalled once the files exist')

  local function journal(world, kind, run)
    local dir = world.ownRoot .. '/settings/arcade-playtest'
    sh('mkdir', '-p', dir)
    local mine = kind == 'created' and json.encode({run = run, launch = run .. '-you-1'})
    write(dir .. '/join.json', mine or 'precious join')
    write(dir .. '/mailbox.json', mine or 'precious box')
    local st = state.new(world.stateDir, run)
    st:record('run', {mode = 'suite', suite = 'demo', report = world.dir .. '/rr-' .. run})
    st:record('client', {role = 'you', name = 'own', launch = run .. '-you-1', dir = world.dir .. '/d', root = world.ownRoot})
    for _, name in ipairs({'/join.json', '/mailbox.json'}) do
      st:record('file', dir .. name)
      if kind == 'created' then st:record('created', dir .. name) end
    end
    return dir
  end
  w = newWorld()
  local dir = journal(w, 'intent', 'refused')
  eq(w:go({'--recover', 'refused'}), 0)
  eq(read(dir .. '/join.json'), 'precious join', 'recovery leaves intent-only files alone')
  eq(read(dir .. '/mailbox.json'), 'precious box')
  assert(assert(state.open(w.stateDir, 'refused')):isFinished())

  w = newWorld()
  dir = journal(w, 'created', 'made')
  eq(w:go({'--recover', 'made'}), 0)
  assert(not exists(dir .. '/join.json') and not exists(dir .. '/mailbox.json'), 'recovery removes what the run created')

  w = newWorld()
  dir = journal(w, 'created', 'linked')
  sh('rm', '-f', dir .. '/join.json')
  write(w.dir .. '/victim', 'victim')
  sh('ln', '-s', w.dir .. '/victim', dir .. '/join.json')
  eq(w:go({'--recover', 'linked'}), 0)
  eq(read(w.dir .. '/victim'), 'victim')
  assert(exists(dir .. '/join.json'), 'a symbolic link is not removed')
  assert(not exists(dir .. '/mailbox.json'))

  w = newWorld()
  dir = journal(w, 'created', 'hardlinked')
  sh('rm', '-f', dir .. '/join.json')
  write(w.dir .. '/other', 'other')
  sh('ln', w.dir .. '/other', dir .. '/join.json')
  eq(w:go({'--recover', 'hardlinked'}), 0)
  eq(read(w.dir .. '/other'), 'other')
  assert(exists(dir .. '/join.json'), 'a file with several links is not removed')

  w = newWorld()
  dir = journal(w, 'created', 'viaLink')
  sh('mv', dir, w.dir .. '/real-protocol')
  sh('ln', '-s', w.dir .. '/real-protocol', dir)
  eq(w:go({'--recover', 'viaLink'}), 0)
  assert(exists(w.dir .. '/real-protocol/join.json'), 'a path through a symbolic link is not followed')
end

local function cleanupFailureTests()
  local w = newWorld()
  w.tickFailsOnceOver = true
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a cleanup tick that throws after completed')
  contains(w:reportText(), 'late boom')
  contains(w:output(), 'late boom')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.stopFails.slot1 = true
  w:at(2, function(self)
    self:finish('a', {{at = 2, kind = 'pass', name = 'x'}}, {a = {'x'}})
    self:finish('b', {{at = 2, kind = 'pass', name = 'y'}}, {b = {'y'}})
  end)
  eq(w:go(), 1, 'an extra that could not be stopped')
  contains(w:reportText(), 'slot1')
  eq(#state.unfinished(w.stateDir), 1, 'the journal stays unfinished so the stop is retried')
  local failedReport = w:reportText()
  local stop = 'systemctl-stop:arcade-playtest-' .. w.run .. '-slot1-'
  contains(failedReport,'Result: FAIL')
  for _ = 1,2 do
    eq(w:go({'--recover',w.run}),0)
    eq(w:count(stop .. 'game.service'),1)
    eq(w:count(stop .. 'launcher.service'),1)
    assert(assert(state.open(w.stateDir,w.run)):isFinished())
    eq(w:reportText(),failedReport)
  end

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  local deps = w:deps()
  deps.report = {copyLog = report.copyLog, new = function(options)
    local rep = report.new(options)
    rep.write = function() error('disk full') end
    return rep
  end}
  eq(main.run(w:argv(), deps), 1, 'a report that cannot be written')
  contains(w:output(), 'disk full')
  eq(#state.unfinished(w.stateDir), 1)
end

local function completedExitTests()
  local w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w:at(3, function(self)
    self:finish('a', {{at = 3, kind = 'pass', name = 'x'}}, {a = {'x'}, b = {'y'}})
    self.alive[self.ctl.clients.a.gamePid] = false
  end)
  w:at(20, function(self) self:finish('b', {{at = 20, kind = 'pass', name = 'y'}}, {a = {'x'}, b = {'y'}}) end)
  eq(w:go(), 0, 'one role completes and exits, the other keeps running to completion')
  absent(w:reportText(), 'ended')
  for _, item in ipairs(w.published.b) do
    assert(not (item.over and item.time < 20), 'the other role was not stopped mid-check')
  end
  eq(#w.ctl.history, 0)

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w:at(3, function(self) self.alive[self.ctl.clients.a.gamePid] = false end)
  eq(w:go(), 1, 'an exit without an outcome is still ended')
  contains(w:reportText(), 'ended')
  contains(w:output(), 'game process ended')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w:at(3, function(self)
    self:putOutcome('a', 'completed', {invocation = 'older-invocation'})
    self.alive[self.ctl.clients.a.gamePid] = false
  end)
  eq(w:go(), 1, 'an outcome of another invocation does not excuse an exit')

  w = newWorld()
  local dir = w.ownRoot .. '/settings/arcade-playtest'
  sh('mkdir', '-p', dir, w.dir .. '/dd')
  write(dir .. '/outcome.json', json.encode({run = 'sv', launch = 'sv-you-1', invocation = 'sv', outcome = 'completed'}))
  local st = state.new(w.stateDir, 'sv')
  st:record('run', {mode = 'suite', suite = 'demo', report = w.dir .. '/rr-sv'})
  st:record('client', {role = 'you', name = 'own', launch = 'sv-you-1', dir = w.dir .. '/dd', root = w.ownRoot})
  st:record('client', {role = 'you', launch = 'sv-you-1', dir = w.dir .. '/dd', outcome = 'ended'})
  eq(w:go({'--recover', 'sv'}), 0)
  local text = read(w.dir .. '/rr-sv/report.txt')
  contains(text, 'completed')
  absent(text, 'ended')
end

local function budgetTests()
  local function failureTime(w)
    for i, line in ipairs(w.out) do
      if line:find('deadline exceeded', 1, true) then return w.outTimes[i] end
    end
  end
  local w = newWorld()
  w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
  eq(w:go(), 1)
  local at = failureTime(w)
  assert(at and at >= 611 and at <= 613, 'budget is sum + 600 from the moment every part published: ' .. tostring(at))

  w = newWorld()
  w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 1000) end)
  w:at(890, function(self) self:restart('you') end)
  w:at(891, function(self) self:putMeta('you', {you = {'a'}}, 5000) end)
  eq(w:go(), 1)
  at = failureTime(w)
  assert(at and at >= 1601 and at <= 1603, 'a rejoin does not extend the budget: ' .. tostring(at))

  w = newWorld()
  w.stageCost, w.ownCheckCost = 600, 400
  eq(w:go(), 1)
  eq(#w.installs, 0)
  eq(w:count('start:you'), 0)
  contains(w:output(), 'startup deadline')

  w = newWorld()
  w.stageCost, w.installCost = 100, 850
  eq(w:go(), 1)
  eq(w:count('start:you'), 0, 'no client starts after the startup budget is gone')
  contains(w:output(), 'startup deadline')

  w = newWorld()
  w.stageCost = 600
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'a slow stage that stays inside the budget still runs')
  local limited
  for i, call in ipairs(w.calls) do
    if call[1] == 'bash' then limited = w.limits[i] end
  end
  assert(limited and limited <= 120)
end

local function gateTests2()
  local function arm(w)
    w:at(2, function(self)
      self.joined.you = true
      self:status('you', {phase = 'joined', session = true})
    end)
    w.curl = function(self)
      return true, json.encode({jsonrpc = '2.0', id = 1, result = {content = {{type = 'text', text = self:launch('you')}}, isError = false}}), 0
    end
  end
  local w = newWorld({mode = 'game'})
  w.unverified = true
  arm(w)
  w:at(60, function(self, ctl) ctl.clients.you.verified = true end)
  eq(w:go(), 0)
  assert(w.time >= 60 and w.time < 70, 'no success before the second port is verified: ' .. w.time)

  w = newWorld({mode = 'game'})
  w.unverified = true
  arm(w)
  w:at(120, function(self, ctl)
    ctl.failed, ctl.over = 'you: second port connection timed out on port 4445', true
    ctl.clients.you.leaveNow = true
  end)
  w:at(121, function(self) self:status('you', {phase = 'left', session = false}) end)
  eq(w:go(), 1)
  contains(w:output(), 'second port connection timed out')
  assert(not exists(w:protocol('you') .. '/mailbox.json'), 'a failed game run leaves no handoff')
end

local function recoveryFailureTests()
  local function stuck(world, run, opts)
    opts = opts or {}
    local rdir = opts.report or world.dir .. '/rr-' .. run
    local st = state.new(world.stateDir, run)
    st:record('run', {mode = 'suite', suite = 'demo', report = rdir})
    st:record('unit', 'arcade-playtest-' .. run .. '-slot1-game.service')
    return st
  end
  local w = newWorld()
  stuck(w, 'absent')
  w.systemctl = function() return false, 'Unit arcade-playtest-absent-slot1-game.service not loaded.\n', 5 end
  eq(w:go({'--recover', 'absent'}), 0, 'an absent unit is not a failure')
  assert(assert(state.open(w.stateDir, 'absent')):isFinished())

  w = newWorld()
  stuck(w, 'busy')
  w.systemctl = function() return false, 'Failed to connect to bus\n', 1 end
  eq(w:go({'--recover', 'busy'}), 1)
  assert(not assert(state.open(w.stateDir, 'busy')):isFinished(), 'a failed stop leaves the journal retryable')
  w.systemctl = nil
  eq(w:go({'--recover', 'busy'}), 0)
  assert(assert(state.open(w.stateDir, 'busy')):isFinished())

  w = newWorld()
  stuck(w, 'blocked')
  w.systemctl = function() return false, 'Failed to connect to bus\n', 1 end
  eq(w:go(), 1, 'a run does not proceed after a failed recovery')
  eq(w:count('stage'), 0)
  assert(state.open(w.stateDir, w.run) == nil, 'no journal for the refused run')
  assert(w:unlocked())

  w = newWorld()
  write(w.dir .. '/afile', 'x')
  stuck(w, 'noreport', {report = w.dir .. '/afile/sub'})
  eq(w:go({'--recover', 'noreport'}), 1, 'an interrupted report that cannot be written')
  assert(not assert(state.open(w.stateDir, 'noreport')):isFinished())
end

local function markerTests()
  local w = newWorld()
  w.onStart = function(self, ctl, c)
    write(self.ownRoot .. '/beamng.log', 'earlier launch\nnothing about this one\n')
    write(self.ownLauncherLog, 'x\n')
  end
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  eq(read(w.report .. '/logs/you-' .. w.run .. '-you-1/beamng.log'), 'log unavailable: launch marker not found\n')
end

local function createTests()
  local w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.missing.slot1 = true
  w:at(2, function(self)
    self:finish('a', {{at = 2, kind = 'pass', name = 'x'}}, {a = {'x'}})
    self:finish('b', {{at = 2, kind = 'pass', name = 'y'}}, {b = {'y'}})
  end)
  eq(w:go(), 0, 'a missing extra folder is created and the run proceeds')
  assert(w:index('create:slot1') < w:index('check:slot1'))
  eq(w:count('create:slot1'), 1)
  eq(w:count('create:own'), 0)
  eq(#w.installs, 2)
end

local function realClientWorld()
  local w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.realCtl = true
  w.clientctl = {new = function(opts)
    w.ctlOpts = opts
    local ctl = require('clientctl').new(opts)
    w.ctl = ctl
    return ctl
  end}
  w.ownership.listener = function(_,port)
    if port == 4450 then return 11 end
    if port == 4446 then return 21 end
  end
  w.ownership.connection = function() return nil end
  local jobs = {}
  function w.sys.spawn(argv, path)
    w.pids = w.pids + 1
    local command = argv[2]
    jobs[w.pids] = {command = command, client = argv[3], path = path, at = w.time + (command:match('start$') and 30 or 3)}
    return w.pids
  end
  function w.sys.wait(pid, block)
    local job = assert(jobs[pid])
    if w.time < job.at then return false end
    jobs[pid] = nil
    local out = ''
    local own = job.command:match('^primary%-') ~= nil
    if job.command == 'prepare' then
      files.prepareOwn(w.clientsHome .. '/' .. job.client .. '/current', w.run, 'demo')
    elseif job.command:match('start$') then
      local game = own and 10 or 20
      w.alive[game] = true
      out = 'game_pid=' .. game .. '\nlauncher_pid=' .. (game + 1) .. '\nlauncher_log_offset=0\ngame_start=1000\nlauncher_start=2000\n'
    else
      if w.onClientStop then w:onClientStop(job.client) end
      w.alive[own and 10 or 20] = nil
    end
    write(job.path, out)
    return true, 0
  end
  return w
end

local function round2Tests()
  local function finishYou(w)
    w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  end

  local w = newWorld()
  w:at(2, function(self)
    self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
    sh('rm', '-f', self:protocol('you') .. '/join.json')
  end)
  eq(w:go(), 0, 'a join request the kit already consumed is simply gone')
  assert(not exists(w:protocol('you') .. '/mailbox.json'))
  eq(#state.unfinished(w.stateDir), 0)

  w = newWorld({mode = 'game'})
  w:at(2, function(self)
    self.joined.you = true
    self:status('you', {phase = 'joined', session = true})
    sh('rm', '-f', self:protocol('you') .. '/join.json')
  end)
  w.curl = function(self)
    return true, json.encode({jsonrpc = '2.0', id = 1, result = {content = {{type = 'text', text = self:launch('you')}}, isError = false}}), 0
  end
  eq(w:go(), 0, 'a game run passes although the kit consumed its request')
  eq(assert(json.decode(read(w:protocol('you') .. '/mailbox.json'))).handoff, true)

  for _, foreign in ipairs({{run = 'later-run', launch = 'later-run-you-1'}, {run = '__RUN__', launch = 'unissued-launch'}, {run = 'later-run'}}) do
    w = newWorld()
    foreign = {run = foreign.run == '__RUN__' and w.run or foreign.run, launch = foreign.launch}
    w:at(2, function(self)
      self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
      write(self:protocol('you') .. '/join.json', json.encode(foreign))
    end)
    eq(w:go(), 0)
    eq(read(w.ownRoot .. '/settings/arcade-playtest/join.json'), json.encode(foreign), 'a later request survives cleanup')
    assert(not exists(w:protocol('you') .. '/mailbox.json'))
  end

  w = newWorld()
  local dir = w.ownRoot .. '/settings/arcade-playtest'
  sh('mkdir', '-p', dir)
  write(dir .. '/join.json', json.encode({run = 'newer', launch = 'newer-you-1'}))
  write(dir .. '/mailbox.json', json.encode({run = 'older', launch = 'someone-elses'}))
  local st = state.new(w.stateDir, 'older')
  st:record('run', {mode = 'suite', suite = 'demo', report = w.dir .. '/rr-older'})
  st:record('client', {role = 'you', name = 'own', launch = 'older-you-1', dir = w.dir .. '/d', root = w.ownRoot})
  st:record('created', dir .. '/join.json')
  st:record('created', dir .. '/mailbox.json')
  eq(w:go({'--recover', 'older'}), 0)
  eq(read(dir .. '/join.json'), json.encode({run = 'newer', launch = 'newer-you-1'}), 'recovery leaves a later run alone')
  assert(exists(dir .. '/mailbox.json'), 'recovery leaves a request of an unissued launch alone')

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  w.failOnOver = true
  eq(w:go(), 1, 'clientctl:tick returning false during cleanup fails the verdict')
  contains(w:reportText(), 'second port ownership failed')

  w = newWorld()
  w:at(2, function(self, ctl) ctl.failed, ctl.over = 'you: kit phase failed', true end)
  w.failOnOver = true
  eq(w:go(), 1)
  local count = select(2, w:reportText():gsub('conductor error', ''))
  eq(count, 0, 'an already known failure is not reported twice')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.onStart = function(self, ctl, c) if c.role == 'a' then self.time = self.time + 950 end end
  eq(w:go(), 1)
  eq(w:count('start:a'), 1)
  eq(w:count('start:b'), 0, 'no further role starts after the startup budget')
  contains(w:output(), 'startup deadline')

  w = newWorld({clients = '{"a":"own","b":"extra"}'})
  w.installCost = 950
  eq(w:go(), 1)
  eq(#w.installs, 1, 'no further install after the startup budget')
  eq(w:count('start:a'), 0)

  if realSys.run({'id', '-u'}) and select(2, realSys.run({'id', '-u'})) ~= '0\n' then
    w = newWorld()
    local locked = w.dir .. '/locked'
    sh('mkdir', '-p', locked .. '/proto')
    write(locked .. '/proto/join.json', json.encode({run = 'lk', launch = 'lk-you-1'}))
    local lk = state.new(w.stateDir, 'lk')
    lk:record('run', {mode = 'suite', suite = 'demo', report = w.dir .. '/rr-lk'})
    lk:record('client', {role = 'you', name = 'own', launch = 'lk-you-1', dir = w.dir .. '/d', root = w.ownRoot})
    lk:record('created', locked .. '/proto/join.json')
    sh('chmod', '000', locked)
    local code = w:go({'--recover', 'lk'})
    sh('chmod', '755', locked)
    eq(code, 1, 'an unreadable parent is a failed removal')
    assert(not assert(state.open(w.stateDir, 'lk')):isFinished())
    eq(w:go({'--recover', 'lk'}), 0, 'it recovers once the parent is readable')
    assert(not exists(locked .. '/proto/join.json'))
  end

  w = realClientWorld()
  w:at(2, function(self, ctl)
    ctl.clients.a.verified, ctl.clients.b.verified = true, true
  end)
  w:at(45, function(self)
    self:finish('a', {{at = 45, kind = 'pass', name = 'x'}}, {a = {'x'}, b = {'y'}})
    self.alive[10] = false
  end)
  w:at(70, function(self) self:finish('b', {{at = 70, kind = 'pass', name = 'y'}}, {a = {'x'}, b = {'y'}}) end)
  eq(w:go(), 0, 'role A completes and exits, role B keeps running and completes (real clientctl)')
  absent(w:reportText(), 'ended')
  contains(w:reportText(), 'PASS y')
  assert(w.time >= 70)
  eq(#w.ctl.history, 0)
end

local function realRestartReportTests()
  for _, case in ipairs({'unloaded','dead','died before stop','terminal before stop','main observed','completed','abort'}) do
    local w = realClientWorld()
    function w:onClientStop(client)
      eq(client,'slot1')
      self:putOutcome('b','stopped',{reason=case == 'abort' and 'abort' or 'unloaded'})
    end
    w:at(45,function(self)
      self.ctl.clients.a.verified = true
      if case == 'dead' then
        eq(self.ctl.clients.b.alive,true,'the guest was alive at the last poll')
        self.alive[20] = false
      elseif case == 'completed' then
        self:putOutcome('b','completed')
      elseif case == 'main observed' then
        self:putOutcome('b','stopped',{reason='unloaded'})
        local tick = self.ctl.tick
        function self.ctl:tick(now)
          self.tick = tick
          assert(os.remove(self.clients.b.protocol .. '/outcome.json'))
          return tick(self,now)
        end
      end
      write(self:protocol('a') .. '/requests.jsonl',json.encode({run=self.run,launch=self:launch('a'),
        invocation=self.run,id='rejoin-b',kind='rejoin',role='b'}) .. '\n')
    end)
    w:at(88,function(self)
      local c = self.ctl.clients.b
      eq(c.serial,2,'the guest started a second launch')
      c.verified = true
      write(c.protocol .. '/status.json',json.encode({run=self.run,launch=c.launch,attempt=1,
        phase='joined',session=true,server='127.0.0.1:30814',player='Guest',ready=true}))
      write(self.serverLog,'Guest is now synced\n',true)
    end)
    w:at(90,function(self)
      for _, role in ipairs({'a','b'}) do
        self:finish(role,{{at=90,kind='pass',name=role}},{a={'a'},b={'b'}})
      end
    end)
    local deps = w:deps()
    if case == 'died before stop' or case == 'terminal before stop' then
      deps.state = setmetatable({new=function(dir,run)
        local journal = state.new(dir,run)
        local record = journal.record
        function journal:record(kind,value)
          record(self,kind,value)
          if kind == 'client' and value.restartRequest == 'rejoin-b' and value.outcome == nil then
            if case == 'died before stop' then w.alive[20] = false
            else w:putOutcome('b','stopped',{reason='unloaded'}) end
          end
        end
        return journal
      end},{__index=state})
    end
    local healthy = case == 'unloaded' or case == 'completed'
    eq(main.run(w:argv(),deps),healthy and 0 or 1,case .. ': ' .. w:output())
    local text = w:reportText()
    contains(text,healthy and 'Result: PASS' or 'Result: FAIL')
    local prior = case == 'completed' and 'completed' or healthy and 'restarted' or 'stopped'
    contains(text,'[b/' .. w.run .. '-b-1] ' .. prior)
    contains(text,'[b/' .. w.run .. '-b-2] completed')
    contains(text,'overall: 2 PASS, 0 FAIL')
    local history = w.ctl.history[1]
    eq(history.restartRequest,'rejoin-b')
    eq(history.restartStopVerified,case == 'unloaded' or case == 'abort')
    if case == 'terminal before stop' or case == 'main observed' then eq(history.priorOutcome.reason,'unloaded') end
  end
end

local function integrityTests()
  local w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'fail', name = 'a', detail = 'seen'}}) end)
  w:at(5, function(self)
    self:restart('you')
    write(self.ctl.history[#self.ctl.history].dir .. '/demo.lines.jsonl', '')
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a FAIL the archive lost')
  contains(w:reportText(), 'FAIL a: seen')

  for _, damage in ipairs({'missing', 'garbage'}) do
    w = newWorld()
    w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}}) end)
    w:at(5, function(self)
      self:restart('you')
      local archive = self.ctl.history[#self.ctl.history].dir .. '/demo.lines.jsonl'
      if damage == 'missing' then sh('rm', '-f', archive) else write(archive, 'not json\n') end
    end)
    w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
    eq(w:go(), 1, 'an archive that is ' .. damage)
    contains(w:reportText(), 'result integrity')
    contains(w:reportText(), 'PASS a')
  end

  w = newWorld()
  w:at(3, function(self)
    self:putMeta('you', {you = {'a'}}, 100)
    self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}})
    self:putLines('you', {{at = 3.1, kind = 'pass', name = 'foreign'}}, {launch = 'another-launch'})
  end)
  w:at(5, function(self)
    self:restart('you')
    local archive = self.ctl.history[#self.ctl.history].dir .. '/demo.lines.jsonl'
    write(archive, read(archive):match('^[^\n]*\n'))
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a shorter archive whose missing line the copy cannot supply')
  contains(w:reportText(), 'result integrity')
  contains(w:reportText(), 'cannot be supplied')

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}}) end)
  w:at(5, function(self)
    self:restart('you')
    local dir = self.ctl.history[#self.ctl.history].dir
    write(dir .. '/demo.lines.jsonl', read(dir .. '/demo.lines.jsonl') .. json.encode({run = self.run, launch = self.run .. '-you-1',
      invocation = self.run, at = self.epoch + 4, kind = 'note', name = 'only in the archive'}) .. '\n')
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'a longer archive adds its lines and passes')
  contains(w:reportText(), 'only in the archive')
  local _, count = w:reportText():gsub('PASS a', '')
  eq(count, 2, 'lines seen by both are listed once per launch')
end

local function deadlineTests()
  local function failureTime(w)
    for i, line in ipairs(w.out) do
      if line:find('deadline exceeded', 1, true) then return w.outTimes[i] end
    end
  end
  local w = newWorld()
  w:at(899.5, function(self) self:finish('you', {{at = 899.5, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a part that completes only after the startup deadline does not count')
  contains(w:output(), 'deadline exceeded')

  w = newWorld()
  w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
  w:at(611, function(self) self:finish('you', {{at = 611, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'an outcome first seen after the budget does not count')
  contains(w:output(), 'deadline exceeded')
  contains(w:reportText(), 'after the deadline')
  absent(w:reportText(), 'completed', 'a late outcome is not reported as an outcome')
  absent(w:reportText(), 'PASS a', 'a late line is not reported')

  assert(main.timeoutSeconds(0 / 0) == nil and main.timeoutSeconds(math.huge) == nil and main.timeoutSeconds(-1) == nil)
  assert(main.timeoutSeconds('10') == nil and main.timeoutSeconds(0) == 0 and main.timeoutSeconds(7.5) == 7.5)
  for _, bad in ipairs({'-5', '"7"'}) do
    w = newWorld()
    w:at(1, function(self)
      local text = json.encode({run = self.run, launch = self:launch('you'), invocation = self.run, required = {you = {'a'}}, timeoutSum = 12345})
      write(self:protocol('you') .. '/meta.json', (text:gsub('12345', bad)))
    end)
    eq(w:go(), 1)
    local at = failureTime(w)
    assert(at and at >= 600 and at <= 603, 'an unusable timeout sum adds nothing: ' .. bad .. ' ' .. tostring(at))
    contains(w:reportText(), 'not a finite number')
  end

  w = newWorld()
  w:at(1, function(self)
    local text = json.encode({run = self.run, launch = self:launch('you'), invocation = self.run, required = {you = {'a'}}, timeoutSum = 12345})
    write(self:protocol('you') .. '/meta.json', (text:gsub('12345', '1e999')))
  end)
  eq(w:go(), 1, 'a metadata file with an out-of-range timeout sum keeps the rest of it')
  local at1 = failureTime(w)
  assert(at1 and at1 >= 600 and at1 <= 603, 'the sum is ignored, the rest is used: ' .. tostring(at1))
  contains(w:reportText(), 'not a finite number')
  contains(w:reportText(), 'required check without a PASS or FAIL')

  w = newWorld()
  w:at(1, function(self)
    local text = json.encode({run = self.run, launch = self:launch('you'), invocation = self.run, required = {you = {'a'}}, timeoutSum = 12345})
    write(self:protocol('you') .. '/meta.json', (text:gsub('12345', '-1e999')))
  end)
  eq(w:go(), 1)
  contains(w:reportText(), 'not a finite number')
  contains(w:reportText(), 'required check without a PASS or FAIL')

  w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
  w:at(0, function(self) self:status('guest', {part = 'running'}) end)
  w:at(1, function(self) self:putMeta('driver', {driver = {'a'}}, 10) end)
  w:at(4, function(self) self:putMeta('guest', {driver = {'a'}}, 20) end)
  eq(w:go(), 1)
  local at = failureTime(w)
  assert(at and at >= 623 and at <= 626, 'the budget is the largest sum plus 600 from when every started part published: ' .. tostring(at))

  w = newWorld({clients = '{"driver":"own","guest":{"kind":"extra","late":true}}'})
  w:at(0, function(self) self:status('guest', {part = 'waiting'}) end)
  w:at(1, function(self) self:putMeta('driver', {driver = {'a'}}, 10) end)
  eq(w:go(), 1)
  at = failureTime(w)
  assert(at and at >= 610 and at <= 613, 'a late role that has not started does not hold the startup budget: ' .. tostring(at))
end

local function verifiedAndFramesTests()
  local w = newWorld()
  w.unverified = true
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a launch whose second port was never verified does not pass')
  contains(w:reportText(), 'second port')
  contains(w:reportText(), 'never verified')

  w = newWorld({clients = '{"driver":"own","guest":{"kind":"extra","late":true}}'})
  w:at(2, function(self)
    self.joined.driver = true
    self:status('driver', {phase = 'joined', session = true, fps = 55})
    self:finish('driver', {{at = 2, kind = 'pass', name = 'a'}}, {driver = {'a'}})
    self:finish('guest', {{at = 2, kind = 'pass', name = 'b'}}, {guest = {'b'}})
  end)
  eq(w:go(), 0)
  contains(w:reportText(), 'not measured')
  absent(w:reportText(), '55.0')
end

local function reportedTests()
  local w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0)
  local reported
  for _, record in ipairs(assert(state.open(w.stateDir, w.run)):records()) do
    if record.kind == 'run' and record.value.reported == true then reported = record.value end
  end
  assert(reported, 'the journal records that the report was written')
  eq(reported.candidate,'report.candidate')
  eq(reported.verdict,0)

  w = newWorld()
  local st = state.new(w.stateDir, 'written')
  local rdir = w.dir .. '/written-report'
  sh('mkdir', '-p', rdir)
  write(rdir .. '/report.txt', 'THE REPORT AS WRITTEN\n')
  st:record('run', {mode = 'suite', suite = 'demo', report = rdir})
  st:record('run', {reported = true})
  st:record('unit', 'arcade-playtest-written-slot1-game.service')
  st:record('client', {role = 'you', name = 'own', launch = 'written-you-1', dir = w.dir .. '/d', root = w.ownRoot})
  local proto = w.ownRoot .. '/settings/arcade-playtest'
  sh('mkdir', '-p', proto)
  write(proto .. '/join.json', json.encode({run = 'written', launch = 'written-you-1'}))
  st:record('created', proto .. '/join.json')
  eq(w:go({'--recover', 'written'}), 0)
  eq(read(rdir .. '/report.txt'), 'THE REPORT AS WRITTEN\n', 'recovery keeps a report that was written')
  assert(w:index('systemctl-stop:arcade-playtest-written-slot1-game.service'), 'units are still stopped')
  assert(not exists(proto .. '/join.json'), 'created files are still removed')
  assert(assert(state.open(w.stateDir, 'written')):isFinished())
end

local function linkAndShotMainTests()
  local w = newWorld()
  local outside = w.dir .. '/outside-log'
  write(outside, 'untouched')
  w.onStart = function(self, ctl, c)
    write(self.ownRoot .. '/beamng.log', 'I|arcade-kit|launch ' .. c.launch .. '\n')
    write(self.ownLauncherLog, 'launcher\n')
  end
  w:at(2, function(self)
    local target = self.report .. '/logs/you-' .. self:launch('you')
    sh('mkdir', '-p', target)
    sh('ln', '-s', outside, target .. '/Launcher.log')
    self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
  end)
  eq(w:go(), 0)
  eq(read(outside), 'untouched', 'a log copy is never written through a link')
  contains(w:reportText(), 'could not copy Launcher.log')

  w = newWorld()
  w:at(2, function(self)
    local c = self.ctl.clients.you
    local capture = c.root .. '/screenshots/arcade-playtest/' .. self.run
    write(capture .. '/' .. c.launch .. '-1.png', 'ONLY')
    local rel = 'screenshots/arcade-playtest/' .. self.run .. '/' .. c.launch
    self:finish('you', {{at = 2, kind = 'look', name = 'hud', detail = 'q', shot = rel .. '-1.png'}}, {})
  end)
  eq(w:go(), 0)
  assert(not exists(w.ownRoot .. '/screenshots/arcade-playtest/' .. w.run), 'an emptied capture folder is removed')
  eq(read(w.report .. '/shots/you-' .. w.run .. '-you-1-1.png'), 'ONLY')

  w = newWorld()
  w:at(2, function(self)
    local c = self.ctl.clients.you
    local capture = c.root .. '/screenshots/arcade-playtest/' .. self.run
    sh('mv', capture, capture .. '.moved')
    sh('mkdir', capture)
    write(capture .. '/' .. c.launch .. '-1.png', 'IMPOSTOR')
    local rel = 'screenshots/arcade-playtest/' .. self.run .. '/' .. c.launch
    self:finish('you', {{at = 2, kind = 'look', name = 'hud', detail = 'q', shot = rel .. '-1.png'}}, {})
  end)
  eq(w:go(), 0)
  assert(not exists(w.report .. '/shots/you-' .. w.run .. '-you-1-1.png'), 'a swapped capture folder is not collected')
  contains(w:output(), 'refused')
end

local function round3Tests()
  local w = newWorld()
  w:at(2, function(self)
    self:putMeta('you', {you = {'a'}}, 100)
    self:putLines('you', {{at = 2, kind = 'pass', name = 'a'}, {at = 2.1, kind = 'note', name = 'n1'}, {at = 2.2, kind = 'note', name = 'n2'}})
  end)
  w:at(5, function(self)
    local old = self:launch('you')
    self:restart('you')
    local c = self.ctl.clients.you
    c.prepared = false
    write(c.protocol .. '/demo.lines.jsonl', self.lineBuffers[old])
  end)
  w:at(6, function(self)
    local c = self.ctl.clients.you
    write(c.protocol .. '/demo.lines.jsonl', '')
    c.prepared = true
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 0, 'a relaunch writing fewer lines than the stale file had')
  contains(w:output(), '[you/' .. w.run .. '-you-2] PASS a')
  absent(w:reportText(), 'result integrity')

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}}) end)
  w:at(5, function(self)
    self.unverified = true
    self:restart('you')
    self.unverified = false
    self.ctl.clients.you.verified = true
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'note', name = 'n'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'a required check passed only by an unverified earlier launch')
  contains(w:reportText(), 'never verified its launcher')

  w = newWorld()
  w:at(3, function(self) self:putMeta('you', {you = {'a'}}, 100); self:putLines('you', {{at = 3, kind = 'pass', name = 'a'}}) end)
  w:at(5, function(self)
    self:restart('you')
    local archive = self.ctl.history[#self.ctl.history].dir .. '/demo.lines.jsonl'
    write(archive, json.encode({run = self.run, launch = self.run .. '-you-1', invocation = self.run, at = self.epoch + 3,
      kind = 'fail', name = 'a', detail = 'archived'}) .. '\n')
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  eq(w:go(), 1, 'an observed PASS and an archived FAIL at the same index')
  contains(w:reportText(), 'result integrity')
  contains(w:reportText(), 'conflicting')

  w = newWorld()
  w:at(3, function(self)
    self:putMeta('you', {you = {'pulse'}}, 100)
    self:putLines('you', {{at = 3, kind = 'pass', name = 'pulse'}})
  end)
  w:at(5, function(self)
    self:restart('you')
    local archive = self.ctl.history[#self.ctl.history].dir .. '/demo.lines.jsonl'
    local line = read(archive)
    write(archive, line .. line)
  end)
  w:at(8, function(self) self:finish('you', {{at = 8, kind = 'pass', name = 'pulse'}}, {you = {'pulse'}}) end)
  eq(w:go(), 0)
  contains(w:reportText(), 'overall: 3 PASS')

  w = newWorld()
  w:at(2, function(self)
    self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
    self.ctl.clients.you.badSamples = 1
  end)
  w:at(5, function(self, ctl) ctl.failed, ctl.over = 'you: second port ownership failed on port 4445', true end)
  eq(w:go(), 1, 'the final outcome arrives between two foreign samples')
  contains(w:reportText(), 'second port ownership failed')

  w = newWorld()
  w:at(2, function(self)
    self.ctl.clients.you.verified = false
    self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
  end)
  w:at(4, function(self) self.ctl.clients.you.verified = true end)
  eq(w:go(), 0, 'the expected peer appears on the same pass as completion')
  assert(w.time >= 4, 'the run waited for the verification')

  w = newWorld()
  w:at(2, function(self)
    self.ctl.clients.you.verified = false
    self.alive[self.ctl.clients.you.gamePid] = false
    self.ctl.clients.you.alive = false
    self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
  end)
  eq(w:go(), 1, 'a completed launch whose game is gone is not waited for and never verified')
  assert(w.time < 60, 'no wait for a dead game')
  contains(w:reportText(), 'never verified')
end

local function round4Tests()
  local cases = {}
  local function case(name, fn) cases[#cases + 1] = {name = name, fn = fn} end

  local function pendingSample(w, setup)
    w:at(2, function(self)
      self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
      local c = self.ctl.clients.you
      c.verified, c.badSamples, c.alive = true, 1, true
      setup(self, c)
    end)
  end

  case('pending foreign sample, game exited', function()
    local w = newWorld()
    pendingSample(w, function(self, c)
      self.alive[c.gamePid] = false
      c.alive = false
    end)
    eq(w:go(), 1, 'a pending foreign sample and a game that exited')
    assert(w.time < 60, 'no wait for a dead game')
    contains(w:output(), 'second port ownership failed on port 4445')
  end)

  case('pending foreign sample, unresolved', function()
    local w = newWorld()
    pendingSample(w, function() end)
    eq(w:go(), 1, 'a foreign sample that stays unresolved')
    assert(w.time >= 125 and w.time < 400, 'failed at the verification limit, not the deadline: ' .. w.time)
    contains(w:output(), 'second port ownership failed on port 4445')
  end)

  case('pending foreign sample, clean sample', function()
    local w = newWorld()
    pendingSample(w, function() end)
    w:at(4, function(self) self.ctl.clients.you.badSamples = 0 end)
    eq(w:go(), 0, 'a clean sample resolves it')
    assert(w.time < 60)
  end)

  local function completedBeforeColdLoad(w, lines)
    w:at(2, function(self)
      local c = self.ctl.clients.you
      c.verified, c.alive = false, true
      self:status('you', {phase = 'joining'})
      self:finish('you', lines, {you = {'a'}}, 10)
    end)
    w:at(150, function(self)
      self.ctl.clients.you.joinedAt = self.time
      self:status('you', {phase = 'joined'})
    end)
  end

  case('extension suite completes before a cold map connects', function()
    local w = newWorld({clients = '{"you":{"kind":"own","start":"demoExtension"}}'})
    completedBeforeColdLoad(w, {{at = 2, kind = 'pass', name = 'a'}})
    w:at(670, function(self) self.ctl.clients.you.verified = true end)
    eq(w:go(), 0, 'the connection window starts at join even if the outcome was published earlier')
    assert(w.time >= 670)
  end)

  case('ownership wait keeps the cutoff for suite results', function()
    local w = newWorld()
    completedBeforeColdLoad(w, {})
    w:at(630, function(self) self:putLines('you', {{at = 630, kind = 'pass', name = 'a'}}) end)
    w:at(670, function(self) self.ctl.clients.you.verified = true end)
    eq(w:go(), 1, 'a required check passed only while waiting for ownership')
    assert(w.time >= 670)
    absent(w:reportText(), 'PASS a')
    contains(w:reportText(), 'after the deadline')
  end)

  case('ownership wait checks that admitted results still match the archive', function()
    local w = newWorld()
    completedBeforeColdLoad(w, {{at = 2, kind = 'pass', name = 'a'}})
    w:at(500, function(self)
      self.lineBuffers[self:launch('you')] = ''
      self:putLines('you', {{at = 2, kind = 'fail', name = 'a'}})
    end)
    w:at(670, function(self) self.ctl.clients.you.verified = true end)
    eq(w:go(), 1, 'a PASS replaced at its original index cannot pass after the ownership wait')
    assert(w.time >= 670)
    contains(w:reportText(), 'result integrity')
    contains(w:reportText(), 'conflicting records')
  end)

  case('an ownership sample can finish across the suite cutoff', function()
    local w = newWorld()
    completedBeforeColdLoad(w, {{at = 2, kind = 'pass', name = 'a'}})
    w:at(612, function(self)
      self.time = 615
      self.ctl.clients.you.verified = true
    end)
    eq(w:go(), 0, 'a tick already checking ownership can finish after the suite cutoff')
    contains(w:reportText(), 'PASS a')
  end)

  case('ownership wait ends at the original joined attempt limit', function()
    local w = newWorld()
    completedBeforeColdLoad(w, {{at = 2, kind = 'pass', name = 'a'}})
    w:at(751, function(self) self.ctl.clients.you.verified = true end)
    eq(w:go(), 1, 'a socket first verified after the ownership deadline cannot pass')
    assert(w.time >= 750 and w.time < 751, 'failed at the original connection limit: ' .. w.time)
    contains(w:output(), 'second port connection timed out on port 4445')
  end)

  case('ownership wait does not extend an unfinished role', function()
    local w = newWorld({clients = '{"you":"own","guest":"extra"}'})
    completedBeforeColdLoad(w, {{at = 2, kind = 'pass', name = 'a'}})
    w:at(670, function(self)
      self.ctl.clients.you.verified = true
      self:finish('guest', {{at = 670, kind = 'pass', name = 'b'}}, {guest = {'b'}})
    end)
    eq(w:go(), 1)
    assert(w.time < 670)
    contains(w:output(), 'deadline exceeded')
  end)

  case('never verified at the limit', function()
    local w = newWorld()
    w:at(2, function(self)
      self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
      local c = self.ctl.clients.you
      c.verified, c.alive = false, true
    end)
    eq(w:go(), 1, 'live, completed and never verified at the limit')
    assert(w.time >= 602 and w.time < 605, 'failed at the initial connection limit: ' .. w.time)
    contains(w:output(), 'second port connection timed out on port 4445')
  end)

  case('a later completed role is checked while an earlier role still runs', function()
    local w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
    w:at(1, function(self) self.joined.driver, self.joined.guest = true, true end)
    w:at(2, function(self)
      self:putMeta('driver', {driver = {'a'}}, 300)
      self:finish('guest', {{at = 2, kind = 'pass', name = 'b'}}, {guest = {'b'}}, 300)
      local c = self.ctl.clients.guest
      c.verified, c.badSamples, c.alive = true, 1, true
    end)
    w:at(160, function(self) self.ctl.clients.guest.badSamples = 0 end)
    w:at(180, function(self) self:finish('driver', {{at = 180, kind = 'pass', name = 'a'}}, {driver = {'a'}}, 300) end)
    eq(w:go(), 1, 'a pending foreign sample on a later role is not hidden by an unfinished earlier role')
    assert(w.time < 160, 'failed at the verification limit, not after the earlier role finished: ' .. w.time)
    contains(w:output(), 'second port ownership failed on port')
  end)

  local function skewing(after)
    return function(self)
      self.reads = 0
      local world = self
      self.sys.mono = function()
        world.reads = world.reads + 1
        if world.reads > after then return world.time + 5 end
        return world.time
      end
    end
  end

  case('clock crosses the deadline inside observe', function()
    local w = newWorld()
    w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
    w:at(609, function(self)
      skewing(1)(self)
      self:putLines('you', {{at = 609, kind = 'pass', name = 'a'}})
      self:putOutcome('you', 'completed')
    end)
    eq(w:go(), 1, 'the clock crosses the deadline while the evidence is read')
    contains(w:output(), 'deadline exceeded')
    contains(w:reportText(), 'after the deadline')
    absent(w:reportText(), 'PASS a', 'a line read after the deadline is not counted')
  end)

  case('clock crosses the deadline after admission', function()
    local w = newWorld()
    w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
    w:at(609, function(self)
      skewing(3)(self)
      self:putLines('you', {{at = 609, kind = 'pass', name = 'a'}})
      self:putOutcome('you', 'completed')
    end)
    eq(w:go(), 1, 'the clock crosses the deadline after the evidence was admitted')
    contains(w:output(), 'deadline exceeded')
  end)

  case('a line first read during cleanup after the deadline', function()
    local w = newWorld()
    w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
    w:at(609, function(self)
      self:putOutcome('you', 'completed')
      local world = self
      local tick = self.ctl.tick
      self.ctl.tick = function(ctl, now)
        if not world.lateWritten then
          world.lateWritten = true
          world.time = 700
          world:putLines('you', {{at = 700, kind = 'pass', name = 'a'}})
        end
        return tick(ctl, now)
      end
    end)
    local code = w:go()
    absent(w:reportText(), 'PASS a', 'a line first read after the deadline is not counted')
    eq(code, 1, 'a required check passed only after the deadline')
    contains(w:reportText(), 'after the deadline')
  end)

  case('a report read that starts before the deadline and ends after it', function()
    local w = newWorld()
    w:at(1, function(self) self:putMeta('you', {you = {'a'}}, 10) end)
    w:at(609, function(self)
      self:putLines('you', {{at = 609, kind = 'pass', name = 'a'}})
      self:putOutcome('you', 'completed')
      self.ctl.clients.you.prepared = false
      self.bumpOnRead = true
    end)
    local deps = w.deps
    function w:deps()
      local d = deps(self)
      local world = self
      d.files = setmetatable({readJsonl = function(path, cursor)
        local a, b = files.readJsonl(path, cursor)
        if world.bumpOnRead and cursor == 0 then world.time = 700 end
        return a, b
      end}, {__index = files})
      return d
    end
    local code = w:go()
    absent(w:reportText(), 'PASS a', 'a line whose read ended after the deadline is not counted')
    eq(code, 1, 'a required check read only past the deadline')
  end)

  case('a clean sample applied after the verification limit', function()
    local w = newWorld()
    w:at(2, function(self)
      self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}})
      local c = self.ctl.clients.you
      c.verified, c.badSamples, c.alive = true, 1, true
      local world = self
      local tick = self.ctl.tick
      self.ctl.tick = function(ctl, now)
        if world.time >= 126 and not world.spanned then
          world.spanned = true
          world.time = 130
          c.badSamples, c.clearedAt = 0, 130
        end
        return tick(ctl, now)
      end
    end)
    eq(w:go(), 1, 'a foreign sample still pending at the limit fails even if a later tick clears it')
    contains(w:output(), 'second port ownership failed on port 4445')
  end)

  case('evidence admitted in time is not late', function()
    local w = newWorld({clients = '{"driver":"own","guest":"extra"}'})
    w:at(2, function(self) self.joined.driver, self.joined.guest = true, true end)
    w:at(5, function(self)
      self:putMeta('driver', {driver = {'a'}}, 100)
      self:putLines('driver', {{at = 5, kind = 'pass', name = 'a'}})
      self:putOutcome('driver', 'completed')
    end)
    eq(w:go(), 1, 'the other part never finishes')
    contains(w:output(), 'deadline exceeded')
    absent(w:reportText(), 'after the deadline', 'evidence admitted in time is not late')
  end)

  local failures = {}
  for _, item in ipairs(cases) do
    local ok, err = pcall(item.fn)
    if not ok then failures[#failures + 1] = item.name .. ': ' .. tostring(err) end
  end
  assert(#failures == 0, table.concat(failures, '\n'))
end

local function round3RecoveryTests()
  local w = newWorld()
  local st = state.new(w.stateDir, 'nomarker')
  local rdir = w.dir .. '/nomarker-report'
  sh('mkdir', '-p', rdir)
  write(rdir .. '/report.txt', 'THE REPORT AS WRITTEN\n')
  st:record('run', {mode = 'suite', suite = 'demo', report = rdir})
  st:record('client', {role = 'you', name = 'own', launch = 'nomarker-you-1', dir = w.dir .. '/d', root = w.ownRoot})
  eq(w:go({'--recover', 'nomarker'}), 0)
  eq(read(rdir .. '/report.txt'), 'THE REPORT AS WRITTEN\n', 'a report that exists is never overwritten')
  assert(assert(state.open(w.stateDir, 'nomarker')):isFinished())

  w = newWorld()
  w:at(2, function(self) self:finish('you', {{at = 2, kind = 'pass', name = 'a'}}, {you = {'a'}}) end)
  local deps = w:deps()
  deps.state = {open = state.open, unfinished = state.unfinished, new = function(dir, run)
    local journal = state.new(dir, run)
    local record = journal.record
    journal.record = function(self, kind, value)
      if kind == 'run' and type(value) == 'table' and value.reported then error('disk full') end
      return record(self, kind, value)
    end
    return journal
  end}
  eq(main.run(w:argv(), deps), 1, 'a failed marker write fails the run')
  contains(w:output(), 'could not record that the report was written')
  contains(w:reportText(), 'Result: FAIL')
  eq(w:go({'--recover', w.run}), 0)
  contains(w:reportText(), 'Result: FAIL')
  eq(w:go({'--recover', w.run}), 0)
  contains(w:reportText(), 'Result: FAIL')

  w = newWorld()
  sh('mkdir','-p',w.report)
  write(w.report .. '/report.txt','Run: foreign\nResult: PASS\n')
  eq(w:go(), 1)
  eq(w:go({'--recover',w.run}),0)
  eq(w:go({'--recover',w.run}),0)
  eq(w:reportText(), 'Run: foreign\nResult: PASS\n')
  absent(w:output(),'Report: ' .. w.report .. '/report.txt')
end

local function publicationFailureTests()
  for _, boundary in ipairs({'initial','finish','rename'}) do
    local w = newWorld()
    w:at(2, function(self) self:finish('you', {{at=2,kind='pass',name='a'}},{you={'a'}}) end)
    local deps = w:deps()
    local stderr
    if boundary == 'initial' then
      deps.err = function(line) stderr = line end
      deps.files = setmetatable({stageReport=function(claim,name,text)
        if name == 'report.txt' then error('no space') end
        return files.stageReport(claim,name,text)
      end},{__index=files})
    elseif boundary == 'finish' then
      deps.state = setmetatable({new=function(dir,run)
        local journal = state.new(dir,run)
        journal.finish = function() error('journal unavailable') end
        return journal
      end},{__index=state})
    end
    if boundary == 'rename' then
      deps.files = setmetatable({publishReport=function() error('publication failure') end},{__index=files})
    end
    local code = main.run(w:argv(),deps)
    eq(code,1,boundary)
    if boundary == 'initial' then
      assert(not exists(w.report .. '/report.txt'))
      eq(w:count('stage'),0)
      contains(stderr,w.run)
      contains(stderr,'no space')
      absent(w:output(),'Report:')
    else
      contains(w:reportText(),'Result: FAIL')
    end
    if boundary == 'rename' then
      assert(assert(state.open(w.stateDir,w.run)):isFinished())
      -- An ordinary start discovers the interrupted final publication in a finished journal.
      local nextRun = newWorld({run='another-run'})
      nextRun.stateDir = w.stateDir
      nextRun:at(2,function(self) self:finish('you',{{at=2,kind='pass',name='a'}},{you={'a'}}) end)
      eq(nextRun:go(),0)
      contains(w:reportText(),'Finalization interrupted')
    end
    for _ = 1,2 do
      eq(w:go({'--recover',w.run}),0)
      contains(w:reportText(),'Run: ' .. w.run)
      contains(w:reportText(),'Result: FAIL')
    end
  end
end

local function reportOwnershipTests()
  for _, change in ipairs({'directory','public file','public link','remove link'}) do
    local w = newWorld()
    local foreign = 'Run: sibling\nResult: PASS\n'
    w:at(2,function(self)
      self:finish('you',{{at=2,kind='pass',name='a'}},{you={'a'}})
    end)
    local deps = w:deps()
    deps.files = setmetatable({publishReport=function(...)
      local public = w.report .. '/report.txt'
      if change == 'directory' then
        assert(os.rename(w.report,w.report .. '-original'))
        sh('mkdir','-p',w.report)
        write(w.report .. '/.report-owner','sibling')
        write(public,foreign)
      elseif change == 'remove link' then
        assert(os.remove(public))
      else
        local replacement = w.report .. '/replacement'
        if change == 'public file' then
          write(replacement,foreign)
        else
          write(w.dir .. '/sibling-report',foreign)
          sh('ln','-s',w.dir .. '/sibling-report',replacement)
        end
        assert(os.rename(replacement,public))
      end
      return files.publishReport(...)
    end},{__index=files})
    eq(main.run(w:argv(),deps),1)
    absent(w:output(),'Report: ' .. w.report .. '/report.txt')
    if change == 'remove link' then eq(w:reportText(),nil) else eq(w:reportText(),foreign) end
    for _ = 1,2 do
      eq(w:go({'--recover',w.run}),0)
      if change == 'remove link' then
        contains(w:reportText(),'Run: ' .. w.run)
        contains(w:reportText(),'Result: FAIL')
      else
        eq(w:reportText(),foreign)
      end
    end
  end

  local owner = newWorld()
  owner:at(2,function(self) self:finish('you',{{at=2,kind='pass',name='a'}},{you={'a'}}) end)
  eq(owner:go(),0)
  local published = owner:reportText()
  sh('test','-L',owner.report .. '/report.txt')
  assert(os.remove(owner.report .. '/report.txt'))
  local other = newWorld({run='other-run'})
  other.checkout, other.report = owner.checkout, owner.report
  other.keep, other.serverLog = owner.keep, owner.serverLog
  eq(other:go(),1,'a second run cannot take an existing claim with a missing public link')
  eq(other:count('stage'),0)
  contains(other:output(),'.report-owner')
  for _ = 1,2 do eq(other:go({'--recover',other.run}),0) end
  eq(owner:reportText(),nil)
  eq(owner:go({'--recover',owner.run}),0)
  eq(owner:reportText(),published,'recovery restores the link to an already published report')
  local copied = owner.dir .. '/copied-report'
  sh('cp','-a',owner.report,copied)
  eq(read(copied .. '/report.txt'),published,'archiving the report folder preserves its public entry')

  local w = newWorld()
  local errors = {}
  local deps = w:deps()
  deps.err = function(line) errors[#errors+1] = line end
  deps.report = {new=function() error('cannot create report directory') end}
  eq(main.run(w:argv(),deps),1)
  eq(#errors,1)
  contains(errors[1],w.run)
  contains(errors[1],'cannot create report directory')
  absent(w:output(),'Report:')
end

local function publishedVerdictTests()
  local w = newWorld()
  w:at(2,function(self) self:finish('you',{{at=2,kind='pass',name='a'}},{you={'a'}}) end)
  local deps = w:deps()
  local out = deps.out
  local foreign = 'Run: sibling\nResult: FAIL\n'
  deps.files = setmetatable({publishReport=function(...)
    files.publishReport(...)
    write(w.report .. '/replacement',foreign)
    assert(os.rename(w.report .. '/replacement',w.report .. '/report.txt'))
    return true
  end},{__index=files})
  deps.out = function(line)
    if line == 'Playtest passed.' then error('output closed') end
    out(line)
  end
  eq(main.run(w:argv(),deps),0,'loss of the public entry or console after committing cannot change the verdict')
  eq(w:reportText(),foreign)
  local retained = assert(w:output():match('Retained report: ([^\n]+)'))
  contains(read(retained),'Result: PASS')
  for _ = 1,2 do eq(w:go({'--recover',w.run}),0) end
  contains(read(retained),'Result: PASS')
  eq(w:reportText(),foreign)
end

local function publicationKillTests()
  local ffi = require('ffi')
  for _, boundary in ipairs({'claimed','provisional','candidate','reported','finished','published'}) do
    local w = newWorld()
    w:at(2,function(self) self:finish('you',{{at=2,kind='pass',name='a'}},{you={'a'}}) end)
    local pid = ffi.C.fork()
    assert(pid >= 0)
    if pid == 0 then
      local function interrupt() ffi.C.kill(ffi.C.getpid(),9) end
      local deps = w:deps()
      deps.state = setmetatable({new=function(dir,run)
        local journal = state.new(dir,run)
        local record, finish = journal.record, journal.finish
        function journal:record(kind,value)
          record(self,kind,value)
          if boundary == 'reported' and kind == 'run' and value.reported then interrupt() end
        end
        function journal:finish()
          finish(self)
          if boundary == 'finished' then interrupt() end
        end
        return journal
      end},{__index=state})
      deps.files = setmetatable({
        claimReport=function(...)
          files.claimReport(...)
          if boundary == 'claimed' then interrupt() end
        end,
        stageReport=function(claim,name,text)
          files.stageReport(claim,name,text)
          if (boundary == 'provisional' and name == 'report.txt') or
            (boundary == 'candidate' and name == 'report.candidate') then interrupt() end
        end,
        publishReport=function(...)
          local ok = files.publishReport(...)
          if boundary == 'published' then interrupt() end
          return ok
        end
      },{__index=files})
      main.run(w:argv(),deps)
      os.exit(42)
    end
    local status = ffi.new('int[1]')
    assert(ffi.C.waitpid(pid,status,0) == pid)
    eq(status[0],9,'child killed at ' .. boundary)
    local verdict = boundary == 'published' and 'Result: PASS' or 'Result: FAIL'
    local original = w:reportText()
    if boundary == 'claimed' then eq(original,nil) else contains(original,verdict) end
    for _ = 1,2 do
      eq(w:go({'--recover',w.run}),0)
      contains(w:reportText(),verdict)
      if boundary == 'published' then eq(w:reportText(),original) end
    end
  end
end

lockTests()
local ok, err = xpcall(function()
  managedServerTests()
  validationTests()
  stageTests()
  gateTests()
  runTests()
  archivedTieTests()
  archivedStopTests()
  progressTests()
  gameTests()
  ownerDeadlineTests()
  logTests()
  shotThroughMain()
  managedPreflightTest()
  signInTest()
  signInTest('managed game exited unsuccessfully (result exit-code, status 7)')
  managedRootSpellingTest()
  recoveryTests()
  reportTests()
  shotTests()
  ownFileTests()
  cleanupFailureTests()
  completedExitTests()
  budgetTests()
  gateTests2()
  recoveryFailureTests()
  markerTests()
  createTests()
  round2Tests()
  realRestartReportTests()
  integrityTests()
  deadlineTests()
  verifiedAndFramesTests()
  reportedTests()
  linkAndShotMainTests()
  round3Tests()
  round4Tests()
  round3RecoveryTests()
  publicationFailureTests()
  publicationKillTests()
  publishedVerdictTests()
  reportOwnershipTests()
end, debug.traceback)
sh('rm', '-rf', '--', tmp)
assert(ok, err)
print('conductor main checks passed')
