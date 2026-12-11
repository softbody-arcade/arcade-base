local json = require('json')
local serviceOwner = require('sys').serviceOwner
local M = {SECOND_PORT_WAIT_SECONDS=600}
local Control = {}
Control.__index = Control

local function openRead(path)
  local f, err, code = io.open(path, 'rb')
  if not f and code ~= 2 then error(err) end
  return f
end

local function read(path)
  local f = openRead(path)
  if not f then return end
  local text = assert(f:read('*a'))
  assert(f:close())
  return text
end

local function logEnd(path)
  local f = openRead(path)
  if not f then return 0 end
  local offset = assert(f:seek('end'))
  local partial = false
  if offset > 0 then
    assert(f:seek('set',offset-1))
    partial = f:read(1) ~= '\n'
  end
  assert(f:close())
  return offset, partial
end

local function statusOf(c, run)
  local text = read(c.protocol .. '/status.json')
  local s = text and json.decode(text)
  if type(s) == 'table' and s.run == run and s.launch == c.launch and type(s.attempt) == 'number' then
    if s.server == nil then s.server = json.null end
    if s.fps == nil then s.fps = json.null end
    return s
  end
end

local function launchOutcome(self, c, directory)
  if self.invocation == nil or self.invocation == json.null then return end
  local text = read(directory .. '/outcome.json')
  local outcome = text and json.decode(text)
  if type(outcome) == 'table' and outcome.run == self.run and outcome.launch == c.launch
    and outcome.invocation == self.invocation and type(outcome.outcome) == 'string' then
    return outcome
  end
end

local function observeTerminal(self, c, refresh)
  if refresh or not c.terminal then
    local outcome = launchOutcome(self, c, c.protocol)
    if outcome and (not c.terminal or (outcome.outcome == 'stopped' and outcome.reason ~= 'unloaded')) then
      c.terminal = outcome
    end
  end
  return c.terminal
end

local function resetEvidence(self, c)
  c.logOffset, c.skipPartial = logEnd(self.serverLog)
  c.synced = {}
end

local function observeMessage(c,line,lineStart)
  local message = line:gsub('\27%[[%d;]*m', ''):gsub('^%s*%[[%d/:%., %-]+%]%s*','')
    :gsub('^%[INFO%]%s*',''):gsub('[!%.]?\r?$','')
  local player = message:match('^(.+) is now synced$')
  if player then c.synced[player] = true end
  if c.pending and c.pending.kind == 'leave' and lineStart >= c.pending.offset
    and message == c.pending.player .. ' Connection Terminated' then
    c.pending.terminated = true
  end
end

local function serverEvents(self, c)
  local log = openRead(self.serverLog)
  if not log then return end
  local size = assert(log:seek('end'))
  if size < c.logOffset then
    c.logOffset, c.skipPartial = 0, false
    if c.pending and c.pending.kind == 'leave' then c.pending.offset = 0 end
  end
  if size > c.logOffset then
    assert(log:seek('set', c.logOffset))
    local text = assert(log:read('*a'))
    for line in text:gmatch('([^\n]*)\n') do
      local lineStart = c.logOffset
      c.logOffset = lineStart + #line + 1
      if c.skipPartial then c.skipPartial = false
      else observeMessage(c,line,lineStart) end
    end
  end
  assert(log:close())
end

function M.new(opts)
  local self = setmetatable({}, Control)
  for k,v in pairs(opts) do self[k] = v end
  assert(self.run:match('^[A-Za-z0-9_-]+$'), 'invalid run id')
  self.dir = self.dir or '.playtest/' .. self.run
  self.prefix = 'arcade-playtest-' .. self.run
  self.clients, self.history, self.requests, self.signals, self.store = {}, {}, {}, {}, {}
  self.over = false
  for _, r in ipairs(self.roles) do
    local root = r.kind == 'own' and self.ownRoot or self.clientsHome .. '/' .. r.name .. '/current'
    local managed = r.kind == 'own' and self.primaryManaged == true
    local launcherLog
    if managed then
      local data = self.clientsHome .. '/primary/launcher' .. (r.auth == 'guest' and '/guest' or '')
      launcherLog = data .. '/Launcher.log'
    end
    self.clients[r.role] = {role=r.role, spec=r, root=root, protocol=root .. '/settings/arcade-playtest',
      managed=managed, launcherLog=launcherLog, port=managed and assert(self.primaryPort) or 4444 + 2*(r.slot or 0), serial=0}
  end
  return self
end

local function client(self, role)
  return assert(self.clients[type(role) == 'table' and role.role or role], 'undeclared role')
end

local function publish(self, c, now)
  local box = {run=self.run,launch=c.launch,heartbeat=self.sys.now(),go=c.go or json.null,joinNow=c.joinNow,
    startNow=c.startNow,leaveNow=c.leaveNow,over=self.over,signals=self.signals,store=self.store,requests=self.requests}
  self.files.writeAtomic(c.protocol .. '/mailbox.json', json.encode(box))
end

local function spawn(self, c, args)
  assert(not c.job, 'client command already running')
  table.insert(args,1,self.clientsBin)
  local command = args[2]
  local path = c.dir .. '/' .. command .. '.log'
  c.job = {pid=self.sys.spawn(args, path), path=path, command=command}
end

local function startPrimary(self, c, auth)
  local prefix, owner = 'arcade-playtest-' .. c.launch .. '-primary-', serviceOwner()
  for _, part in ipairs({'launcher','game'}) do
    self.state:record('unit',{type='primary', name=prefix .. part .. '.service', launch=c.launch, owner=owner, part=part})
  end
  c.primaryOwner = owner
  local args = {'primary-start','--launch',c.launch,'--owner',owner,'--port',tostring(c.port),'--auth',auth,
    '--bind-to',self.prefix .. '.service'}
  if self.signIn then args[#args + 1] = '--sign-in' end
  spawn(self,c,args)
end

local function prepared(self, c)
  local leaseStart = self.sys.mono()
  local now = self.sys.now()
  self.created = self.created or {}
  for _, name in ipairs({'mailbox.json','join.json'}) do
    local path = c.protocol .. '/' .. name
    if not self.created[path] then
      self.state:record('created',path)
      self.created[path] = true
    end
  end
  c.prepared = true
  publish(self, c, now)
  local own = c.spec.kind == 'own'
  local auth = c.spec.auth
  if auth == nil then auth = own and 'account' or 'guest' end
  local join = {run=self.run,role=c.role,kind=c.spec.kind,auth=auth,managed=c.managed or nil,
    launch=c.launch,launcherPort=c.port,
    serverPort=self.serverPort,serverName='arcade playtest',attempt=1,suite=self.suite or json.null,
    invocation=self.invocation or json.null,late=c.spec.late,start=c.spec.start,resumeAt=c.resumeAt or json.null,
    expires=own and now + 300 or 0,once=own}
  self.files.writeAtomic(c.protocol .. '/join.json',json.encode(join))
  resetEvidence(self,c)
  if c.managed then
    startPrimary(self,c,auth)
  elseif own then
    spawn(self,c,{'own-start','--launch',c.launch})
    c.job.startedMono = leaseStart
  else
    local unit = self.prefix .. '-' .. c.spec.name
    self.state:record('unit',unit .. '-game.service')
    self.state:record('unit',unit .. '-launcher.service')
    spawn(self,c,{'start',c.spec.name,'--slot',tostring(c.spec.slot),'--launch',c.launch,
      '--unit-prefix',self.prefix,'--bind-to',self.prefix .. '.service'})
  end
end

local function reply(self, c, err)
  self.requests[c.pending.id] = {state=err and 'failed' or 'done',error=err}
  c.pending = nil
end

local function fail(self, c, reason)
  self.failed, self.over = self.failed or c.role .. ': ' .. reason, true
  for _, target in pairs(self.clients) do
    if target.pending then reply(self,target,self.failed) end
  end
end

local function beginLaunch(self, c, resumeAt, joinNow)
  c.serial = c.serial + 1
  c.launch = self.run .. '-' .. c.role .. '-' .. c.serial
  c.dir, c.resumeAt = self.dir .. '/' .. c.launch, resumeAt
  local ok, out = self.sys.run({'mkdir','-p','-m','700','--',c.dir})
  assert(ok,out)
  c.attempt, c.cursor, c.prepared = 1, 0, false
  c.joinNow, c.startNow, c.leaveNow = joinNow, false, false
  c.left, c.stopped, c.ended, c.verified = false, false, false, false
  c.terminal = nil
  c.go, c.granted, c.status, c.joinedAt = nil, nil, nil, nil
  c.gamePid, c.launcherPid, c.gameStart, c.launcherStart, c.launcherOffset = nil, nil, nil, nil, nil
  c.primaryOwner, c.signInClosed = nil, nil
  c.badSamples, c.alive = 0, nil
  self.state:record('client',{role=c.role,name=c.spec.name,launch=c.launch,dir=c.dir,root=c.root,launcherLog=c.launcherLog})
  if self.signIn then
    startPrimary(self,c,'account')
    return
  end
  for _, name in ipairs({'join.json','mailbox.json'}) do self.state:record('file',c.protocol .. '/' .. name) end
  if self.suite then
    local captured, identity = pcall(self.files.captureFolder,c.root,self.run,c.capture)
    if not captured then fail(self,c,identity); return end
    if not c.capture then
      c.capture = identity
      self.state:record('client',{role=c.role,launch=c.launch,capture=identity})
    end
  end
  if c.spec.kind == 'own' and not c.managed then
    local preparedOwn, reason = pcall(self.files.prepareOwn,c.root,self.run,self.suite)
    if not preparedOwn then fail(self,c,reason); return end
    prepared(self,c)
  else
    spawn(self,c,{'prepare',c.managed and 'primary' or c.spec.name,self.run,self.suite})
  end
end

function Control:start(role)
  if self.over then return false, self.failed or 'run over' end
  local c = client(self,role)
  assert(c.serial == 0,'client already started')
  beginLaunch(self,c,nil,false)
  return not self.failed, self.failed
end

function Control:joined(role)
  local c = client(self,role)
  local s = c.status
  return not c.stopped and not c.ended and not c.left and s ~= nil and s.phase == 'joined' and s.session == true
    and s.server == '127.0.0.1:' .. self.serverPort and type(s.player) == 'string' and s.player ~= ''
    and c.synced[s.player] == true
end

local function stop(self, c)
  if c.managed then spawn(self,c,{'primary-stop','--launch',c.launch,'--owner',c.primaryOwner})
  elseif c.spec.kind == 'own' then spawn(self,c,{'own-stop'})
  else spawn(self,c,{'stop',c.spec.name,'--unit-prefix',self.prefix}) end
end

local function record(self, c, outcome, restart)
  local item = {role=c.role,launch=c.launch,dir=c.dir,outcome=outcome,verified=c.verified == true}
  if restart then
    item.restartRequest = restart.id
    item.priorOutcome = restart.priorOutcome
    item.restartStopVerified = restart.liveStop
  end
  self.state:record('client',item)
  self.history[#self.history + 1] = item
end

local function ownLog(self)
  if self.ownLauncherLog then return self.ownLauncherLog end
  local home
  if os.getenv('ARCADE_TEST_MODE') == '1' then home = os.getenv('ARCADE_PASSWD_HOME') end
  if not home or home == '' then
    local ok, uid = self.sys.run({'id','-u'})
    assert(ok,uid)
    local found, account = self.sys.run({'getent','passwd',assert(uid:match('^(%d+)'))})
    assert(found,account)
    home = assert(account:match('^[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(/[^:]*):'))
  end
  assert(home:sub(1,1) == '/', 'invalid account home')
  return home .. '/.local/share/BeamMP-Launcher/Launcher.log'
end

local function copyFile(self, src, dst, offset, marker)
  local input = openRead(src)
  if not input then return end
  local ok, err = pcall(function()
    local output = self.files.writer(dst)
    local copied, reason = pcall(function()
      if offset and offset <= assert(input:seek('end')) then
        assert(input:seek('set',offset))
      else
        assert(input:seek('set',0))
      end
      if marker then
        local scanned = 0
        for line in input:lines() do
          local at = line:find(marker,1,true)
          if at and line:sub(at+#marker):match('^%s*$') then assert(output:write(line,'\n')); break end
          scanned = scanned + #line + 1
          if scanned >= 262144 then scanned = 0; coroutine.yield() end
        end
      end
      while true do
        local chunk, readError = input:read(262144)
        assert(not readError,readError)
        if not chunk then break end
        assert(output:write(chunk))
        if #chunk == 262144 then coroutine.yield() end
      end
    end)
    local closed, closeError = pcall(output.close, output)
    if not copied then error(reason,0) end
    if not closed then error(closeError,0) end
  end)
  input:close()
  if not ok then error(err,0) end
end

local function archive(self, c)
  local names = {'join.json','mailbox.json','status.json','requests.jsonl','meta.json','outcome.json'}
  if self.suite then
    names[#names+1] = self.suite .. '.lines.jsonl'
    names[#names+1] = self.suite .. '.txt'
  end
  for _,name in ipairs(names) do copyFile(self,c.protocol .. '/' .. name,c.dir .. '/' .. name) end
  local own = c.spec.kind == 'own'
  copyFile(self,c.root .. '/beamng.log',c.dir .. '/beamng.log',nil,own and 'launch ' .. c.launch)
  local launcher = c.launcherLog or (own and ownLog(self) or self.clientsHome .. '/' .. c.spec.name .. '/launcher/Launcher.log')
  copyFile(self,launcher,c.dir .. '/Launcher.log',c.launcherOffset)
end

local function collect(self, c)
  local job = c.job
  if not job then return end
  local done, code = self.sys.wait(job.pid,false)
  if not done then return end
  c.job = nil
  local output = read(job.path) or ''
  local stopping = job.command == 'stop' or job.command == 'own-stop' or job.command == 'primary-stop'
  if code ~= 0 then
    if stopping then c.stopFailed = true end
    fail(self,c,job.command .. ' failed: ' .. output)
  elseif job.command == 'prepare' then
    if not self.over then prepared(self,c) end
  elseif stopping then
    c.stopped = true
    if not self.over then c.archive = coroutine.create(function() archive(self,c) end) end
  else
    local values = {}
    for line in output:gmatch('[^\r\n]+') do
      local key, number = line:match('^([a-z_]+)=(%d+)$')
      if key then values[key] = tonumber(number) end
    end
    c.gamePid, c.launcherPid, c.launcherOffset = values.game_pid, values.launcher_pid, values.launcher_log_offset
    if not c.gamePid or c.gamePid <= 0 or not c.launcherPid or c.launcherPid <= 0 then
      fail(self,c,job.command .. ': missing game or launcher PID')
    elseif c.managed then
      c.gameStart, c.launcherStart = values.game_start, values.launcher_start
      if not c.gameStart or c.gameStart <= 0 or not c.launcherStart or c.launcherStart <= 0 or not c.launcherOffset then
        fail(self,c,job.command .. ': missing managed process identity')
      else
        self.state:record('client',{role=c.role,launch=c.launch,gamePid=c.gamePid,gameStart=c.gameStart,
          launcherPid=c.launcherPid,launcherStart=c.launcherStart,launcherLogOffset=c.launcherOffset})
      end
    end
  end
end

local function checkOwnership(self, c, now, done)
  local s, own = c.status, self.ownership
  if not done and s.phase == 'waitGo' and (not c.spec.late or c.joinNow) then
    local second, err = own:listener(c.port+1)
    local peer, peerError = own:connection(c.gamePid,c.port)
    if not err and (not second or second == c.launcherPid) and own:listener(c.port) == c.launcherPid
      and not peerError and peer == c.launcherPid and own:serverOk(self.serverUnit,self.serverPort,self.serverClaim) then
      if not c.go or now >= c.go['until'] then
        if not c.granted then resetEvidence(self,c); c.granted = true end
        c.go = {attempt=c.attempt,['until']=now+15}
      end
      return
    end
  end
  c.go = nil
  if s.phase ~= 'joined' then return end
  local mono = self.sys.mono()
  c.joinedAt = c.joinedAt or mono
  local listener, listenError, listeners = own:listener(c.port+1)
  local peer, peerError, peers = own:connection(c.gamePid,c.port+1)
  local function foreign(set)
    for pid in pairs(set or {}) do if pid ~= c.launcherPid then return true end end
    return false
  end
  local unclear = listenError == 'incomplete' or listenError == 'cannot list listeners'
    or peerError == 'incomplete' or peerError == 'cannot list connections'
  local bad = not unclear and ((listener and listener ~= c.launcherPid) or (peer and peer ~= c.launcherPid)
    or foreign(listeners) or foreign(peers))
  if bad then
    c.badSamples = (c.badSamples or 0) + 1
    if c.badSamples >= 2 then fail(self,c,'second port ownership failed on port ' .. (c.port+1)) end
    return
  end
  local checkedAt = self.sys.mono()
  if not c.verified and checkedAt - c.joinedAt >= M.SECOND_PORT_WAIT_SECONDS then
    fail(self,c,'second port connection timed out on port ' .. (c.port+1))
  elseif not listenError and not peerError and listener == c.launcherPid and peer == c.launcherPid then
    if (c.badSamples or 0) > 0 then c.clearedAt = checkedAt end
    c.badSamples = 0
    c.verified = true
  end
end

local function managedAlive(self, c)
  local args = {self.clientsBin,'primary-status','--launch',c.launch,'--owner',c.primaryOwner,
    '--game-pid',tostring(c.gamePid),'--game-start',tostring(c.gameStart),
    '--launcher-pid',tostring(c.launcherPid),'--launcher-start',tostring(c.launcherStart)}
  if self.signIn then args[#args + 1] = '--sign-in' end
  local ok, output, code = self.sys.run(args,5,0.5)
  if code == 4 and self.signIn then return nil end
  if not ok and code ~= 3 then
    fail(self,c,'managed process verification failed: ' .. output)
    return false
  end
  if ok then
    local listener, err = self.ownership:listener(c.port)
    if listener ~= c.launcherPid or err then
      fail(self,c,'managed launcher listener changed on port ' .. c.port .. (err and ': ' .. err or ''))
      return false
    end
  end
  return ok
end

local function launchAlive(self, c)
  if c.managed then return managedAlive(self, c) end
  return (self.sys.run({'kill','-0','--',tostring(c.gamePid)}))
end

local function activeForRestart(self, c)
  if c.stopped or not c.gamePid or not c.launcherPid or not launchAlive(self, c) then return false end
  if c.managed then return true end
  local listener, err = self.ownership:listener(c.port)
  return listener == c.launcherPid and not err
end

local function request(self, source, r)
  if type(r) ~= 'table' or r.run ~= self.run or r.launch ~= source.launch or type(r.id) ~= 'string'
    or (r.invocation ~= nil and r.invocation ~= self.invocation) then return end
  local err
  if r.kind == 'signal' and type(r.name) == 'string' then
    local group = self.signals[source.role] or {}
    group[r.name] = true
    self.signals[source.role] = group
  elseif r.kind == 'store' and type(r.key) == 'string' then
    self.store[r.key] = r.value
  elseif r.kind == 'join' or r.kind == 'leave' or r.kind == 'rejoin' then
    local c = self.clients[r.role]
    if not c then err = 'undeclared role'
    elseif c.pending then err = 'request already running'
    elseif c.ended or c.serial == 0 then err = 'client unavailable'
    else
      c.pending = {id=r.id, kind=r.kind, resumeAt=type(r.opts) == 'table' and r.opts.resumeAt or nil}
      if r.kind == 'leave' then
        c.pending.player = c.status and c.status.player or ''
        c.pending.offset = logEnd(self.serverLog)
        c.leaveNow = true
      elseif r.kind == 'rejoin' or c.left then
        local pending = c.pending
        pending.active = activeForRestart(self, c)
        if self.failed then return end
        pending.priorOutcome = observeTerminal(self, c, true)
        self.state:record('client', {role = c.role, launch = c.launch, restartRequest = r.id,
          priorOutcome = pending.priorOutcome, restartActive = pending.active})
        c.pending.restart, c.pending.waitReady = true, true
      else
        c.joinNow = true
      end
      return
    end
  else
    err = 'invalid request'
  end
  self.requests[r.id] = {state=err and 'failed' or 'done',error=err}
end

local function advance(self, c, now)
  local p = c.pending
  if p and p.restart then
    c.go = nil
    if c.archive then
      local ok, err = coroutine.resume(c.archive)
      if not ok then c.archive = nil; fail(self,c,err); return end
      if coroutine.status(c.archive) == 'dead' then
        c.archive = nil
        local archived = launchOutcome(self,c,c.dir)
        local outcome = 'stopped'
        if p.priorOutcome then
          outcome = p.priorOutcome.outcome
        elseif archived and archived.outcome == 'completed' then
          outcome = 'completed'
        elseif p.liveStop and archived and archived.outcome == 'stopped' and archived.reason == 'unloaded' then
          outcome = 'restarted'
        end
        if archived and archived.outcome == 'stopped' and archived.reason ~= 'unloaded' then outcome = 'stopped' end
        record(self,c,outcome,p)
        p.restart = false
        beginLaunch(self,c,p.resumeAt,true)
      end
    elseif not c.job and not p.stopIssued then
      local active = activeForRestart(self, c)
      if self.failed then return end
      p.priorOutcome = observeTerminal(self, c, true)
      p.liveStop = p.active and active and p.priorOutcome == nil
      p.stopIssued = true
      stop(self,c)
    end
    return
  end
  if not c.gamePid or c.stopped or c.ended or c.left then
    if c.left and p and p.kind == 'leave' then reply(self,c) end
    return
  end
  local alive = launchAlive(self, c)
  if alive == nil or self.failed then return end
  c.alive = alive
  if self.signIn then
    if not alive then c.signInClosed = true; record(self,c,'closed') end
    return
  end
  local s = c.status
  if p and p.kind == 'leave' then
    if not alive or (p.terminated and s and s.phase == 'left' and s.session == false) then
      c.left = true
      reply(self,c)
    end
    c.go = nil
    return
  end
  local done = c.terminal and c.terminal.outcome == 'completed'
  if done then
    c.go = nil
  elseif not alive then
    c.ended = true
    record(self,c,'ended')
    fail(self,c,'game process ended')
    return
  end
  if not s then
    c.go = nil
    return
  end
  if not done and (s.phase == 'failed' or s.phase == 'lost' or s.phase == 'refused') then
    local detail = type(s.detail) == 'string' and (': ' .. s.detail) or ''
    fail(self,c,'kit phase ' .. s.phase .. detail)
    return
  end
  if alive then checkOwnership(self,c,now,done) end
  if not self.failed and p and self:joined(c.role) and (not p.waitReady or s.ready == true) then
    reply(self,c)
  end
end

local function verifyCompleted(self, now, attempts)
  now = now or self.sys.now()
  for _, r in ipairs(self.roles) do
    if self.failed then break end
    local c, saved = self.clients[r.role], attempts[r.role]
    if c.prepared then c.status = statusOf(c,self.run) end
    if c.pending or c.launch ~= saved.launch or c.attempt ~= saved.attempt
      or (c.status and c.status.attempt ~= saved.attempt) then
      return false, r.role .. ': client changed while waiting for second port ownership'
    end
    if saved.completed and c.gamePid and not c.stopped and not c.ended and not c.left then
      c.alive = launchAlive(self,c)
      if c.alive and c.status and not self.failed then checkOwnership(self,c,now,true) end
    end
    if c.prepared then
      c.go, c.startNow = nil, false
      publish(self,c,now)
    end
  end
  return not self.failed, self.failed
end

function Control:tick(now, attempts)
  local own = self.ownership
  if own and own.begin then own:begin() end
  local ok, a, b = pcall(attempts and verifyCompleted or self.step, self, now, attempts)
  if own and own.finish then own:finish() end
  if not ok then error(a, 0) end
  return a, b
end

function Control:step(now)
  now = now or self.sys.now()
  for _,r in ipairs(self.roles) do
    local c = self.clients[r.role]
    collect(self,c)
    if c.prepared then
      if not c.stopped and not (c.pending and c.pending.restart) then observeTerminal(self, c) end
      c.status = statusOf(c,self.run)
      if c.status and c.status.attempt ~= c.attempt then
        c.attempt, c.go, c.granted, c.joinedAt, c.verified, c.badSamples = c.status.attempt, nil, nil, nil, false, 0
        resetEvidence(self,c)
      end
      serverEvents(self,c)
    end
  end
  if not self.over then
    for _,r in ipairs(self.roles) do
      local c = self.clients[r.role]
      if c.prepared and not c.stopped then
        local records, cursor = self.files.readJsonl(c.protocol .. '/requests.jsonl',c.cursor)
        for _,req in ipairs(records) do request(self,c,req) end
        c.cursor = cursor
      end
    end
    for _,r in ipairs(self.roles) do
      if self.over then break end
      advance(self,self.clients[r.role],now)
    end
  end
  if not self.over and not self.barrier then
    local all = true
    for _,r in ipairs(self.roles) do
      if not r.late and not self:joined(r) then all = false end
    end
    self.barrier = all
  end
  for _,r in ipairs(self.roles) do
    local c = self.clients[r.role]
    if c.prepared then
      c.startNow = not self.over and self.barrier == true and self:joined(r)
      if self.over then
        c.go = nil
        if self.failed and r.kind == 'own' then c.leaveNow = true end
      end
      publish(self,c,now)
      if self.failed and r.kind == 'extra' and not c.stopped and not c.stopFailed and not c.job then stop(self,c) end
    end
  end
  return not self.failed, self.failed
end

return M
