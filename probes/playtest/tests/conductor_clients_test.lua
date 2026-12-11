package.path = 'probes/playtest/conductor/?.lua;probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local roles = require('roles')
local ownership = require('ownership')
local clientctl = require('clientctl')
local json = require('json')
local files = require('files')
local filesystem = require('sys')
local mailbox = require('arcadePlaytest/mailbox')
local ffi = require('ffi')
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]

local function eq(actual, expected)
  assert(actual == expected, ('expected %s, got %s'):format(tostring(expected), tostring(actual)))
end

local function roleTests()
  local default = assert(roles.parse(nil, 2))[1]
  eq(default.role, 'you')
  eq(default.name, 'own')
  eq(default.auth, 'account')
  eq(default.late, false)
  eq(default.start, 'synced')
  for _, declaration in ipairs({'{','{}','[]','{"a":"own","b":"own"}','{"a":"extra"}',
    '{"bad-name":"own"}','{"z":"own","a":"extra","b":"extra","c":"extra"}',
    '{"a":{"kind":"own","auth":"anonymous"}}','{"a":{"kind":"own","auth":false}}',
    '{"a":"own","b":{"kind":"extra","auth":"account"}}',
    '{"a":{"kind":"own","late":"true"}}','{"a":{"kind":"own","start":false}}'}) do
    local list, err = roles.parse(declaration, 2)
    assert(not list and err, declaration)
  end
  local list = assert(roles.parse('{"z":"extra","m":"own","a":{"kind":"extra","late":true,"start":"gameMod"}}', 2))
  eq(list[1].name, 'slot1')
  eq(list[1].role, 'a')
  eq(list[1].late, true)
  eq(list[1].start, 'gameMod')
  eq(list[3].slot, 2)
  eq(list[1].auth, 'guest')
  eq(list[2].auth, 'account')
  eq(assert(roles.parse('{"player":{"kind":"own","auth":"guest"}}', 2))[1].auth, 'guest')
  assert(not roles.parse('{"a":"own","b":"extra"}', 0))
end

local function fsCommand(argv)
  local ok, out = filesystem.run(argv)
  assert(ok, out)
  return out
end

local function read(path)
  local f, err, code = io.open(path, 'rb')
  if not f and code == 2 then return nil end
  assert(f, err)
  local result = assert(f:read('*a'))
  assert(f:close())
  return result
end

local function write(path, text, append)
  local f = assert(io.open(path, append and 'ab' or 'wb'))
  assert(f:write(text))
  assert(f:close())
end

local function listener(port, pid)
  return ('tcp LISTEN 0 128 *:%d *:* users:(("launcher",pid=%d,fd=5))\n'):format(port, pid)
end

local function serverListeners(port, pid)
  return ('tcp LISTEN 0 128 127.0.0.1:%d *:* users:(("BeamMP-Server",pid=%d,fd=5))\n'
    .. 'udp UNCONN 0 0 127.0.0.1:%d *:* users:(("BeamMP-Server",pid=%d,fd=6))\n'):format(port, pid, port, pid)
end

local function pair(game, peer, port, ephemeral)
  local a, b = '127.0.0.1:' .. ephemeral, '127.0.0.1:' .. port
  return ('ESTAB 0 0 %s %s users:(("game",pid=%d,fd=7))\nESTAB 0 0 %s %s users:(("launcher",pid=%d,fd=8))\n')
    :format(a, b, game, b, a, peer)
end

local tmp
local serial = 0
local function fixture(declaration, managed)
  serial = serial + 1
  local dir = tmp .. '/' .. serial
  local home = dir .. '/clients'
  local own = managed and home .. '/primary/current' or dir .. '/own'
  local ownPort = managed and 4450 or 4444
  local extra, third, runDir = home .. '/slot1/current', home .. '/slot2/current', dir .. '/report'
  fsCommand({'mkdir','-p',own,extra,third,home .. '/slot1/launcher',home .. '/slot2/launcher',home .. '/primary/launcher/guest',runDir})
  local f = {time=0, epoch=1800000000, listeners=serverListeners(30814, 77) .. listener(ownPort, 11) .. listener(4446, 21)
      .. listener(4448, 31),
    connections=pair(10,11,ownPort,52010) .. pair(20,21,4446,52020) .. pair(30,31,4448,52030), active=true, jobs={},
    calls={}, alive={}, roots={first=own,second=extra,third=third}, records={}, firstBoxes={}, prepared={},
    report=runDir, ssCalls=0}
  local log = dir .. '/server.log'
  write(log, '[INFO] Ann is now synced\n')
  local function protocol(role, name)
    return f.roots[role] .. '/settings/arcade-playtest/' .. name
  end
  function f:log(message) write(log, '[12:30:04] [INFO] ' .. message .. '\n', true) end
  function f:box(role) return assert(json.decode(assert(read(protocol(role, 'mailbox.json'))))) end
  function f:join(role) return assert(json.decode(assert(read(protocol(role, 'join.json'))))) end
  function f:status(role, phase, player, ready, attempt, detail)
    local session = phase == 'joined'
    write(protocol(role, 'status.json'), json.encode({run='run1',launch=self:join(role).launch,
      attempt=attempt or 1,phase=phase,detail=detail,player=player or '',session=session,
      server=session and '127.0.0.1:30814' or nil,ready=ready == true}))
  end
  function f:kit(role)
    return mailbox.new({read=function(path) return read(self.roots[role] .. '/' .. path) end,
      write=function(path, text) write(self.roots[role] .. '/' .. path,text) end,
      now=function() return self.epoch + self.time end,encode=json.encode,decode=json.decode},self:join(role))
  end
  local sys = {}
  function sys.now() return f.epoch + f.time end
  function sys.mono() return f.time end
  function sys.run(argv, limit, grace)
    if argv[1] == 'ss' then
      f.ssCalls = f.ssCalls + 1
      if f.hangSs then return filesystem.run({'sh','-c','trap "" TERM; sleep 30'}, limit, grace) end
      if f.failSs then return false,'ss: failed' end
      if argv[2] == '-ltunpH' then return true,f.listeners end
      eq(argv[2], '-tnpH')
      f.time = f.time + (f.connectionLookupSeconds or 0)
      return true,f.connections
    elseif argv[1] == 'systemctl' then
      assert(argv[#argv] == 'test-server')
      return true, 'ActiveState=' .. (f.active and 'active' or 'inactive') .. '\nMainPID=77\nControlGroup=/unit/test-server.service\n'
    elseif argv[1] == 'cat' and argv[2]:match('^/proc/%d+/cgroup$') then
      local path = argv[2] == '/proc/78/cgroup' and '/unit/test-server.service/child' or '/unit/test-server.service-other'
      return true, table.concat({'0','',path}, ':') .. '\n'
    elseif argv[1] == 'kill' then
      eq(argv[2], '-0')
      return f.alive[tonumber(argv[#argv])] == true, ''
    elseif argv[1] == 'clients' and argv[2] == 'primary-status' then
      eq(argv[3],'--launch')
      eq(argv[4],f:join('first').launch)
      eq(argv[5],'--owner')
      eq(argv[6],f.ctl.clients.first.primaryOwner)
      eq(table.concat(argv,' ',7),'--game-pid 10 --game-start 1000 --launcher-pid 11 --launcher-start 2000')
      if f.reused then return false,'managed game process identity changed',1 end
      if not f.alive[10] then return false,'',3 end
      return true,''
    elseif argv[1] == 'mkdir' then
      assert(argv[#argv]:sub(1,#dir + 1) == dir .. '/')
      return true, fsCommand(argv)
    end
    error('unexpected synchronous command ' .. table.concat(argv, ' '))
  end
  local nextPid = 500
  local function journalled(kind, value)
    for _, record in ipairs(f.records) do
      if record.kind == kind and record.value == value then return true end
    end
    return false
  end
  local function prepare(role)
    assert(journalled('file',protocol(role,'mailbox.json')))
    assert(journalled('file',protocol(role,'join.json')))
    files.prepareOwn(f.roots[role], 'run1', 'demo')
    f.prepared[role] = true
  end
  local wrappedFiles = {readJsonl=files.readJsonl, prepareOwn=function() prepare('first') end,
    captureFolder=files.captureFolder, writer=files.writer}
  function wrappedFiles.writeAtomic(path, text)
    for role in pairs(f.roots) do
      if path == protocol(role, 'mailbox.json') or path == protocol(role, 'join.json') then
        assert(journalled('created', path), 'creation is journalled before the file is published')
      end
      if path == protocol(role, 'mailbox.json') then
        assert(f.prepared[role], 'mailbox before preparation')
        local box = assert(json.decode(text))
        if not f.firstBoxes[box.launch] then
          eq(read(protocol(role, 'join.json')), '')
          f.firstBoxes[box.launch] = box
        end
      end
    end
    return files.writeAtomic(path,text)
  end
  function sys.spawn(argv, path)
    eq(argv[1], 'clients')
    local command = argv[2]
    local primary = command:match('^primary%-') or argv[3] == 'primary'
    local role = (primary or command:match('^own%-')) and 'first' or (argv[3] == 'slot1' and 'second' or 'third')
    local delay = 3
    if command == 'own-start' or command == 'start' or command == 'primary-start' then
      delay = 30
      eq(f:join(role).serverName, 'arcade playtest')
      assert(f.firstBoxes[f:join(role).launch])
      if command == 'primary-start' then
        local join = f:join(role)
        eq(join.launcherPort,4450)
        local owner = argv[6]
        assert(#owner == 24 and owner:match('^[0-9a-f]+$'))
        eq(table.concat(argv,' ',3),'--launch ' .. join.launch .. ' --owner ' .. owner .. ' --port 4450 --auth ' .. join.auth .. ' --bind-to arcade-playtest-run1.service')
        local claims = {}
        for _, record in ipairs(f.records) do
          local claim = record.value
          if record.kind == 'unit' and type(claim) == 'table' and claim.launch == join.launch then
            eq(claim.type,'primary')
            eq(claim.owner,owner)
            claims[claim.part] = claim.name
          end
        end
        local prefix = 'arcade-playtest-' .. join.launch .. '-primary'
        eq(claims.launcher,prefix .. '-launcher.service')
        eq(claims.game,prefix .. '-game.service')
      elseif command == 'start' then
        local args = {}
        for i = 4,#argv,2 do args[argv[i]] = argv[i+1] end
        local name = argv[3]
        eq(args['--slot'],name:match('%d+'))
        eq(args['--bind-to'],'arcade-playtest-run1.service')
        eq(args['--launch'],f:join(role).launch)
        assert(journalled('unit',args['--unit-prefix'] .. '-' .. name .. '-game.service'))
        assert(journalled('unit',args['--unit-prefix'] .. '-' .. name .. '-launcher.service'))
      end
    elseif command == 'prepare' then
      eq(table.concat(argv, ' '), 'clients prepare ' .. argv[3] .. ' run1 demo')
      f.prepared[role] = false
    else
      assert(command == 'stop' or command == 'own-stop' or command == 'primary-stop')
      if command == 'primary-stop' then
        eq(table.concat(argv,' ',3),'--launch ' .. f:join('first').launch .. ' --owner ' .. f.ctl.clients.first.primaryOwner)
      end
    end
    nextPid = nextPid + 1
    f.jobs[nextPid] = {command=command, role=role, at=f.time + delay, path=path}
    f.calls[command] = (f.calls[command] or 0) + 1
    return nextPid
  end
  function sys.wait(pid, block)
    eq(block, false)
    local job = assert(f.jobs[pid])
    if f.time < job.at then return false end
    f.jobs[pid] = nil
    local game = ({first=10,second=20,third=30})[job.role]
    local text = 'diagnostic from stderr\n'
    if job.command == 'prepare' then
      if f.failPrepare then write(job.path, 'prepare refused'); return true,1 end
      prepare(job.role)
    elseif job.command:match('start$') then
      f.alive[game] = true
      text = text .. 'game_pid=' .. game .. '\nlauncher_pid=' .. (game+1) .. '\n'
      if game == 10 then text = text .. 'launcher_log_offset=4\n' end
      if job.command == 'primary-start' then text = text .. 'game_start=1000\nlauncher_start=2000\n' end
    else
      f.alive[game] = nil
      write(f.roots[job.role] .. '/beamng.log','final game line\n',true)
      local launcher = job.command == 'primary-stop' and f.ctl.clients.first.launcherLog or game == 10 and dir .. '/own-launcher.log'
        or home .. '/' .. (game == 20 and 'slot1' or 'slot2') .. '/launcher/Launcher.log'
      write(launcher,'final launcher line\n',true)
    end
    write(job.path,text)
    return true,0
  end
  f.roles = assert(roles.parse(declaration or '{"first":"own"}', 2))
  f.ownership = ownership.new{sys=sys}
  f.ctl = clientctl.new{sys=sys,files=wrappedFiles,ownership=f.ownership,
    state={record=function(_,kind,value) table.insert(f.records,{kind=kind,value=value}) end},
    dir=runDir, run='run1',invocation='i1',suite='demo',serverPort=30814,serverUnit='test-server',serverLog=log,
    clientsBin='clients',roles=f.roles,ownRoot=own,clientsHome=home,ownLauncherLog=dir .. '/own-launcher.log',
    primaryManaged=managed,primaryPort=ownPort}
  function f:tick(delta, attempts)
    self.time = self.time + (delta or 0)
    return self.ctl:tick(sys.now(),attempts)
  end
  function f:boot(role)
    self.ctl:start(role)
    if managed or role ~= 'first' then self:tick(3) end
    self:tick(30)
  end
  function f:joined(role, player)
    self:status(role,'joined',player,true)
    self:log(player .. ' is now synced')
    self:tick()
    assert(self.ctl:joined(role))
  end
  f.protocol = protocol
  return f
end

local function authTests()
  local f = fixture('{"first":{"kind":"own","auth":"guest"},"second":"extra"}',true)
  f:boot('first')
  eq(f.calls['primary-start'], 1, 'managed own role uses its isolated service launch')
  f:boot('second')
  eq(f:join('first').kind, 'own')
  eq(f:join('first').auth, 'guest')
  eq(f:join('first').managed, true)
  eq(f:join('second').auth, 'guest')
  eq(f:join('second').managed, nil)
  local timeout = 'Complete or skip BeamNG First Drive in the playtest window. Timed out waiting for the player.'
  f:status('first','failed',nil,false,1,timeout)
  f:tick()
  eq(f.ctl.failed, 'first: kit phase failed: ' .. timeout)
  local legacy = fixture()
  legacy:boot('first')
  eq(legacy:join('first').auth, 'account')
  eq(legacy:join('first').managed, nil)
end

local function managedOwnershipTests()
  local function ready()
    local f = fixture('{"first":"own"}',true)
    f:boot('first')
    f:status('first','waitGo')
    f:tick()
    assert(type(f:box('first').go) == 'table' and f:box('first').go ~= json.null)
    return f
  end
  local f = ready()
  f.listeners = f.listeners:gsub('pid=11,','pid=12,')
  f:tick()
  eq(f.ctl.failed,'first: managed launcher listener changed on port 4450')
  eq(f:box('first').go,json.null)
  f = ready()
  f.reused = true
  f:tick()
  assert(f.ctl.failed:find('managed game process identity changed',1,true))
  eq(f:box('first').go,json.null)
  f = ready()
  local first, owner = f:join('first').launch, f.ctl.clients.first.primaryOwner
  f:kit('first'):append{kind='rejoin',role='first'}
  f:tick()
  write(f.protocol('first','outcome.json'),json.encode({run='run1',launch=first,invocation='i1',
    outcome='stopped',reason='unloaded'}))
  f:tick(3)
  f:tick(3)
  f:tick(30)
  eq(f.calls['primary-stop'],1)
  eq(f.calls['primary-start'],2)
  assert(f:join('first').launch ~= first)
  assert(f.ctl.clients.first.primaryOwner ~= owner)
  eq(f.ctl.history[1].outcome,'restarted')
end

local function goTests()
  local f = fixture()
  f:boot('first')
  f:status('first','waitGo')
  local goodListeners, goodConnections = f.listeners, f.connections
  local function noGo()
    f:tick()
    eq(f:box('first').go,json.null)
  end
  f.connections = pair(10,99,4444,52010) .. pair(999,11,4444,52011)
  noGo()
  eq(f.ctl.clients.first.status.server,json.null)
  eq(f.ctl.clients.first.status.fps,json.null)
  f.connections = goodConnections
  f.listeners = goodListeners .. listener(4445,99)
  noGo()
  f.listeners = goodListeners:gsub('pid=77,','pid=99,')
  noGo()
  f.listeners = goodListeners .. listener(30814,77)
  noGo()
  f.listeners = goodListeners:gsub('udp UNCONN [^\n]+\n','')
  noGo()
  f.listeners = goodListeners:gsub('pid=11,','pid=99,')
  noGo()
  f.listeners, f.active = goodListeners,false
  noGo()
  f.active = true
  f.listeners = goodListeners:gsub('pid=77,','pid=78,')
  f:tick()
  local go = f:box('first').go
  eq(go.attempt,1)
  eq(go['until'],f.epoch + f.time + 15)
  local kit, issued = f:kit('first'), f.time
  kit:poll()
  f.time = issued + 9.9
  eq(kit:leaseOk(),true)
  f.time = issued + 10.1
  eq(kit:leaseOk(),false)
  f:tick()
  kit:poll()
  f.time = issued + 14.9
  eq(kit:goFor(1),true)
  f.time = issued + 15.1
  eq(kit:goFor(1),false)
  f:status('first','joined','Ann',true)
  f:tick()
  eq(f.ctl:joined('first'),false)
  f:log('Mary Ann is now synced')
  f:log('Ann is now synced later')
  f:tick()
  eq(f.ctl:joined('first'),false)
  f:status('first','joined','',true)
  f:log('Ann is now synced')
  f:tick()
  eq(f.ctl:joined('first'),false)
  f:status('first','joined','Ann',true)
  f:tick()
  eq(f:box('first').startNow,true)
  f.connections = f.connections .. pair(10,11,4445,52111):match('^[^\n]*\n')
  f:tick(40)
  assert(not f.ctl.failed,'a one-sided ss snapshot has no proven foreign peer')
  f.connections = goodConnections
  f.listeners = f.listeners .. listener(4445,11)
  f.connections = f.connections .. pair(10,11,4445,52110)
  f:tick()
  f:tick(81)
  assert(not f.ctl.failed)
end

local function failureTests()
  for _,role in ipairs({'first','second'}) do
    for _,fault in ipairs({'listener','timeout','peer'}) do
      local f = fixture('{"first":"own","second":"extra"}')
      f:boot(role)
      f:joined(role,'Guest')
      local own = role == 'first'
      local second = own and 4445 or 4447
      if fault == 'listener' then f.listeners = f.listeners .. listener(second,99)
      elseif fault == 'peer' then f.connections = f.connections .. pair(own and 10 or 20,99,second,52601)
      else
        f.epoch = f.epoch + 900
        f:tick(599)
        assert(not f.ctl.failed)
      end
      f:tick(fault == 'timeout' and 1 or 0)
      if fault ~= 'timeout' then
        assert(not f.ctl.failed, role .. ' ' .. fault .. ': one foreign sample is not enough')
        f:tick(0)
      end
      assert(f.ctl.failed, role .. ' ' .. fault)
      if own then eq(f:box(role).leaveNow,true) else eq(f.calls.stop,1) end
      f:tick(4)
      eq(f.calls['own-stop'],nil)
    end
  end
  local f = fixture('{"first":"own","second":"extra"}')
  f.failPrepare = true
  f.ctl:start('second')
  f:tick(4)
  assert(f.ctl.failed and not next(f.firstBoxes) and not f.calls.start)
  f = fixture('{"first":"own","second":"extra"}')
  f.ctl.files.prepareOwn = function() error('unsafe own folder') end
  f.ctl:start('first')
  assert(f.ctl.failed and not next(f.firstBoxes))
  f.ctl:start('second')
  eq(f.calls.prepare,nil)
end

local function lifecycleTests()
  local f = fixture('{"first":"own","second":{"kind":"extra","late":true}}')
  f:boot('first')
  f:joined('first','Ann')
  eq(f:box('first').startNow,true)
  f.listeners = f.listeners .. listener(4445,11)
  f.connections = f.connections .. pair(10,11,4445,52110)
  f.ctl:start('second')
  for _ = 1,33 do
    f:tick(1)
    eq(f:box('first').heartbeat,f.epoch + f.time)
  end
  local first, second = f:kit('first'),f:kit('second')
  f:status('second','waitGo')
  f:tick()
  eq(f:box('second').startNow,false)
  eq(f:box('second').go,json.null)
  local join = first:append{kind='join',role='second'}
  local duplicate = first:append{kind='rejoin',role='second'}
  local unknown = first:append{kind='leave',role='another'}
  f:tick()
  eq(f:box('second').joinNow,true)
  eq(f:box('first').requests[duplicate].state,'failed')
  eq(f:box('first').requests[unknown].state,'failed')
  f:joined('second','Guest.1')
  eq(f:box('first').requests[join].state,'done')
  eq(f:box('second').startNow,true)
  eq(f:box('second').joinNow,true)
  local path = f.protocol('second','requests.jsonl')
  write(path,json.encode{run='old',launch=f:join('second').launch,id='old',kind='signal',name='stale'} .. '\n')
  write(path,json.encode{run='run1',launch='old',id='old',kind='signal',name='stale'} .. '\n',true)
  local signal = second:append{kind='signal',name='present'}
  second:append{kind='store',key='turn',value=1}
  local complete = read(path)
  local store = second:append{kind='store',key='position',value={x=9}}
  local pending = read(path)
  write(path,pending:sub(1,-2))
  f:tick()
  eq(f:box('first').signals.second.present,true)
  eq(f:box('first').signals.second.stale,nil)
  eq(f:box('second').requests[signal].state,'done')
  eq(f:box('second').requests[store],nil)
  first:append{kind='store',key='turn',value=2}
  write(path,complete:match('^[^\n]*\n'))
  f:tick()
  write(path,pending)
  f:tick()
  eq(f:box('second').requests[store].state,'done')
  eq(f:box('first').store.position.x,9)
  eq(f:box('first').store.turn,2)
  local old = f:join('second').launch
  local restart = first:append{kind='rejoin',role='second',opts={resumeAt='again'}}
  f:tick()
  for _ = 1,40 do
    f:tick(1)
    eq(f:box('first').heartbeat,f.epoch + f.time)
  end
  local fresh = f:join('second')
  assert(old ~= fresh.launch)
  eq(fresh.resumeAt,'again')
  eq(f.firstBoxes[fresh.launch].store.position.x,9)
  eq(f:box('second').joinNow,true)
  local archived = assert(f.ctl.history[1])
  eq(archived.outcome,'stopped', 'missing suite shutdown evidence')
  eq(archived.launch,old)
  eq(read(archived.dir .. '/beamng.log'),'final game line\n')
  eq(read(archived.dir .. '/Launcher.log'),'final launcher line\n')
  eq(read(archived.dir .. '/requests.jsonl'),pending)
  f:log('Impostor is now synced')
  for _, ident in ipairs({{'run1',old},{'other',fresh.launch}}) do
    write(f.protocol('second','status.json'),json.encode({run=ident[1],launch=ident[2],attempt=1,
      phase='joined',player='Impostor',ready=true,session=true,server='127.0.0.1:30814'}))
    f:tick()
    eq(f.ctl:joined('second'),false)
  end
  f:status('second','joined','Guest.1',true)
  f:tick()
  eq(f.ctl:joined('second'),false)
  f:status('second','joined','Guest.2',false)
  f:log('Guest.2 is now synced')
  f:tick()
  assert(f.ctl:joined('second'))
  eq(f:box('first').requests[restart],nil)
  f:status('second','joined','Guest.2',true)
  f:tick()
  eq(f:box('first').requests[restart].state,'done')
  local after = f:kit('second'):append{kind='signal',name='new'}
  local leave = first:append{kind='leave',role='second'}
  f:tick()
  eq(f:box('second').leaveNow,true)
  eq(f:box('second').requests[after].state,'done')
  f.alive[20] = false
  f:tick()
  eq(f:box('first').requests[leave].state,'done')
  first:append{kind='join',role='second'}
  f:tick()
  for _ = 1,40 do f:tick(1) end
  assert(f:join('second').launch ~= fresh.launch)
  f:joined('second','Guest.3')
  f.alive[20] = false
  f:tick()
  eq(f.ctl.history[#f.ctl.history].outcome,'ended')
  eq(f.ctl.history[#f.ctl.history].launch,f:join('second').launch)
  assert(f.ctl.failed)
end

local function ownRestartTest()
  local f = fixture('{"first":"own","second":"extra"}')
  f:boot('first')
  f:boot('second')
  local old = f:join('first').launch
  local dir = f.report:match('^(.*)/report$')
  write(dir .. '/own-launcher.log','old\nthis launch\n')
  write(f.roots.first .. '/beamng.log','old game messages\nI|arcade-kit|launch ' .. old .. '\njoined\n')
  f:status('first','waitGo')
  f:tick()
  eq(f:box('first').go.attempt,1)
  f:kit('second'):append{kind='rejoin',role='first'}
  f:tick()
  eq(f.calls['own-stop'],1)
  eq(f:box('first').go,json.null)
  for _=1,35 do
    f:tick(1)
    eq(f:box('second').heartbeat,f.epoch + f.time)
  end
  local archived = assert(f.ctl.history[1])
  eq(archived.outcome,'stopped', 'missing suite shutdown evidence')
  eq(archived.launch,old)
  eq(read(archived.dir .. '/beamng.log'),'I|arcade-kit|launch ' .. old .. '\njoined\nfinal game line\n')
  eq(read(archived.dir .. '/Launcher.log'),'this launch\nfinal launcher line\n')
end

local function testAccountLauncherLog()
  local f = fixture()
  f:boot('first')
  local home = f.report:match('^(.*)/report$')
  local launcherDir = home .. '/.local/share/BeamMP-Launcher'
  fsCommand({'mkdir','-p',launcherDir})
  write(launcherDir .. '/Launcher.log','old\naccount launcher log\n')
  f.ctl.ownLauncherLog = nil
  assert(ffi.C.setenv('ARCADE_TEST_MODE','1',1) == 0)
  assert(ffi.C.setenv('ARCADE_PASSWD_HOME',home,1) == 0)
  f:kit('first'):append{kind='rejoin',role='first'}
  f:tick()
  f:tick(3)
  assert(not f.ctl.failed,f.ctl.failed)
  local archived = assert(f.ctl.history[1])
  eq(read(archived.dir .. '/Launcher.log'),'account launcher log\n')
end

local function failOutstandingRequests()
  local f = fixture('{"first":"own","second":{"kind":"extra","late":true}}')
  f:boot('first')
  f:boot('second')
  f:joined('first','Ann')
  local id = f:kit('first'):append{kind='join',role='second'}
  f:tick()
  f.listeners = f.listeners .. listener(4445,99)
  f:tick()
  f:tick()
  assert(f.ctl.failed)
  eq(assert(f:box('first').requests[id]).state,'failed')
end

local function leaveAndAttemptTests()
  local f = fixture()
  f:boot('first')
  f:status('first','waitGo')
  f:tick()
  f:log('Ann is now synced')
  local log = f.ctl.serverLog
  write(log,'[INFO] Mary ',true)
  f:status('first','waitGo','',false,2)
  f:tick()
  write(log,'Ann is now synced\n',true)
  eq(f:box('first').go.attempt,2)
  f:status('first','joined','Ann',true,2)
  f:tick()
  eq(f.ctl:joined('first'),false)
  f:log('Ann is now synced')
  f:log('Ann Connection Terminated')
  f:tick()
  assert(f.ctl:joined('first'))
  write(log,'[INFO] Ann Connection ',true)
  local id = f:kit('first'):append{kind='leave',role='first'}
  f:tick()
  write(log,'Terminated\n',true)
  f:status('first','left','Ann',false,2)
  f:log('Mary Ann Connection Terminated')
  f:tick()
  eq(f:box('first').requests[id],nil)
  f:log('Ann Connection Terminated')
  f:tick()
  eq(f:box('first').requests[id].state,'done')
end

local function completedRoleTests()
  local function outcome(f, role, value, invocation)
    write(f.protocol(role,'outcome.json'),json.encode({run='run1',launch=f:join(role).launch,
      invocation=invocation or 'i1',outcome=value}))
  end
  local function twoRoles()
    local f = fixture('{"first":"own","second":"extra"}')
    f:boot('first')
    f:boot('second')
    f:joined('first','Ann')
    f:joined('second','Guest')
    f.listeners = f.listeners .. listener(4447,21)
    f.connections = f.connections .. pair(20,21,4447,52120)
    return f
  end
  local f = twoRoles()
  outcome(f,'first','completed')
  f.alive[10] = false
  f:tick(130)
  assert(not f.ctl.failed,f.ctl.failed)
  eq(#f.ctl.history,0)
  eq(f.ctl.over,false)
  eq(f:box('second').over,false)
  eq(f.ctl.clients.first.ended,false)
  eq(f.ctl:joined('second'),true)
  f:tick(1)
  assert(not f.ctl.failed)

  f = twoRoles()
  outcome(f,'first','completed','another-invocation')
  f.alive[10] = false
  f:tick()
  assert(f.ctl.failed and f.ctl.failed:find('game process ended',1,true))
  eq(f.ctl.history[1].outcome,'ended')

  f = twoRoles()
  outcome(f,'first','stopped')
  f.alive[10] = false
  f:tick()
  assert(f.ctl.failed and f.ctl.history[1].outcome == 'ended', 'only completed is a normal exit')

  f = twoRoles()
  write(f.protocol('first','outcome.json'),json.encode({run='run1',launch='another-launch',invocation='i1',outcome='completed'}))
  f.alive[10] = false
  f:tick()
  assert(f.ctl.failed, 'an outcome of another launch does not count')

  f = twoRoles()
  f.listeners = f.listeners .. listener(4445,11)
  f.connections = f.connections .. pair(10,11,4445,52110)
  f:tick()
  eq(f.ctl.clients.first.verified,true)
  outcome(f,'first','completed')
  f:tick(130)
  assert(not f.ctl.failed,f.ctl.failed)
  f.connections = f.connections .. pair(10,99,4445,52601)
  f.listeners = f.listeners .. listener(4445,99)
  f:tick()
  f:tick()
  assert(f.ctl.failed and f.ctl.failed:find('second port ownership failed',1,true), 'a foreign second-port peer fails a completed role too')
end

local function restartEvidenceTest()
  for _, case in ipairs({
    {nil, nil, 'stopped'}, {'abort', nil, 'stopped'}, {nil, 'abort', 'stopped'},
    {'unloaded', nil, 'stopped'}, {nil, 'unloaded', 'restarted'}, {nil, 'cleanup', 'stopped'},
    {'abort', 'unloaded', 'stopped', true}, {'unloaded', 'unloaded', 'stopped', true}
  }) do
    local f = fixture('{"first":"own","second":"extra"}')
    f:boot('first')
    f:boot('second')
    f:joined('first','Ann')
    f:joined('second','Guest')
    local launch = f:join('second').launch
    local function terminal(reason)
      write(f.protocol('second','outcome.json'),json.encode({run='run1',launch=launch,
        invocation='i1',outcome='stopped',reason=reason}))
    end
    if case[1] then terminal(case[1]) end
    if case[4] then
      f:tick()
      assert(os.remove(f.protocol('second','outcome.json')))
    end
    local id = f:kit('first'):append{kind='rejoin',role='second'}
    f:tick()
    if case[2] then terminal(case[2]) end
    for _ = 1,40 do f:tick(1) end
    local history = assert(f.ctl.history[1])
    eq(history.outcome,case[3])
    eq(history.restartRequest,id)
    eq(history.launch,launch)
    for _, record in ipairs(f.records) do
      local value = record.value
      if record.kind == 'client' and value.restartRequest == id and value.outcome == nil then
        eq(value.launch,launch)
        eq(value.priorOutcome and value.priorOutcome.reason,case[1])
      end
    end
  end
end

local function completedRejoinTest()
  local f = fixture('{"first":"own","second":"extra"}')
  f:boot('first')
  f:boot('second')
  f:joined('first','Ann')
  f:joined('second','Guest')
  local restart = f:kit('first'):append{kind='rejoin',role='second'}
  f:tick()
  for _ = 1,40 do f:tick(1) end
  local fresh = f:join('second')
  write(f.protocol('second','outcome.json'),json.encode({run='run1',launch=fresh.launch,invocation='i1',outcome='completed'}))
  f:joined('second','Guest.2')
  eq(f:box('first').requests[restart].state,'done')
  assert(not f.ctl.failed,f.ctl.failed)
end

local function barrierTests()
  local f = fixture('{"first":"own","second":"extra"}')
  f:boot('first')
  f:boot('second')
  f:joined('first','Ann')
  eq(f:box('first').startNow,false)
  f:joined('second','Guest')
  eq(f:box('first').startNow,true)
  eq(f:box('second').startNow,true)
  local leave = f:kit('second'):append{kind='leave',role='first'}
  f:tick()
  f.alive[10] = false
  f:tick()
  eq(f:box('second').requests[leave].state,'done')
  eq(f:box('second').startNow,true,'a role that left does not take the barrier back')
  local rejoin = f:kit('second'):append{kind='rejoin',role='second'}
  f:tick()
  for _ = 1,40 do f:tick(1) end
  eq(f:box('second').startNow,false)
  f:joined('second','Guest.2')
  eq(f:box('second').startNow,true,'a rejoined role starts when its own launch is joined')
  assert(not f.ctl.failed,f.ctl.failed)

  f = fixture('{"first":"own","second":{"kind":"extra","late":true}}')
  f:boot('first')
  f:boot('second')
  f:joined('first','Ann')
  f:status('second','waitGo')
  local join = f:kit('first'):append{kind='join',role='second'}
  f:kit('second'):append{kind='leave',role='first'}
  f:tick()
  f.alive[10] = false
  f:tick()
  f:joined('second','Guest.1')
  eq(f:box('second').startNow,true,'a late role starts when joined, whatever the others do')
  eq(f:box('first').requests[join].state,'done')
end

local function captureTests()
  local f = fixture()
  fsCommand({'mkdir','-p',f.roots.first .. '/screenshots/arcade-playtest/run1'})
  f.ctl:start('first')
  assert(f.ctl.failed and f.ctl.failed:find('capture folder',1,true),'a run folder that exists on the first launch is refused')
  assert(not next(f.firstBoxes),'nothing is published for a refused launch')

  f = fixture()
  f:boot('first')
  local capture = f.roots.first .. '/screenshots/arcade-playtest/run1'
  assert(f.ctl.clients.first.capture,'the identity of the run folder is recorded')
  local journalled = false
  for _, record in ipairs(f.records) do
    if record.kind == 'client' and record.value.capture == f.ctl.clients.first.capture then journalled = true end
  end
  assert(journalled,'and journalled')
  fsCommand({'mv',capture,capture .. '.moved'})
  fsCommand({'mkdir',capture})
  f:kit('first'):append{kind='rejoin',role='first'}
  f:tick()
  for _ = 1,6 do f:tick(1) end
  assert(f.ctl.failed and f.ctl.failed:find('not the directory created for this run',1,true),f.ctl.failed)

  f = fixture()
  f:boot('first')
  f:kit('first'):append{kind='rejoin',role='first'}
  f:tick()
  for _ = 1,6 do f:tick(1) end
  assert(not f.ctl.failed,'the same folder is accepted on a later launch: ' .. tostring(f.ctl.failed))
end

local function linkTests()
  local f = fixture()
  f:boot('first')
  local outside = tmp .. '/outside-' .. serial
  fsCommand({'mkdir','-p',outside})
  write(outside .. '/keep','untouched')
  fsCommand({'ln','-s',outside .. '/keep',f.ctl.clients.first.dir .. '/beamng.log'})
  f:kit('first'):append{kind='rejoin',role='first'}
  f:tick()
  for _ = 1,6 do f:tick(1) end
  eq(read(outside .. '/keep'),'untouched')
  assert(f.ctl.failed,'an archive that cannot be written exclusively fails the run')
end

local function coldMapOwnershipTests()
  for _, client in ipairs({
    {role='first',port=4451,game=10,launcher=11},
    {role='second',port=4447,game=20,launcher=21},
  }) do
    local function loading()
      local f = fixture('{"first":"own","second":"extra"}',true)
      f:boot(client.role)
      f.listeners = f.listeners .. listener(client.port,client.launcher)
      f:status(client.role,'joined','Guest',false)
      f:tick()
      return f
    end

    local f = loading()
    f:tick(130)
    assert(not f.ctl.failed,tostring(f.ctl.failed))
    eq(f.ctl.clients[client.role].verified,false)
    f.connections = f.connections .. pair(client.game,client.launcher,client.port,52110)
    f:tick(1)
    eq(f.ctl.clients[client.role].verified,true,'the late second-port connection is owned by the launcher')

    f = loading()
    f:tick(599)
    assert(not f.ctl.failed,tostring(f.ctl.failed))
    f:tick(1)
    eq(f.ctl.failed,client.role .. ': second port connection timed out on port ' .. client.port)
  end

  local f = fixture()
  f:boot('first')
  f:status('first','joined','Ann',false)
  f:tick()
  f:tick(599)
  f:status('first','joined','Ann',false,2)
  f:tick(1)
  assert(not f.ctl.failed,tostring(f.ctl.failed))
  f:tick(599)
  assert(not f.ctl.failed,tostring(f.ctl.failed))
  f:tick(1)
  eq(f.ctl.failed,'first: second port connection timed out on port 4445')
end

local function ownershipWaitTests()
  local f = fixture()
  f:boot('first')
  f:joined('first','Ann')
  local c = f.ctl.clients.first
  local attempts = {first={launch=c.launch,attempt=c.attempt,completed=true}}
  local request = f:kit('first'):append{kind='rejoin',role='first'}
  f.listeners = f.listeners .. listener(4445,11)
  f.connections = f.connections .. pair(10,11,4445,52110)
  eq(f:tick(1,attempts),true)
  eq(c.verified,true)
  eq(f:box('first').heartbeat,f.epoch + f.time)
  eq(f:box('first').startNow,false)
  eq(f:box('first').requests[request],nil)
  eq(f.calls['own-stop'],nil)

  f:status('first','joined','Ann',false,2)
  eq(f:tick(1,attempts),false)
  eq(c.attempt,1,'an ownership wait cannot switch to a new join attempt')

  f = fixture()
  f:boot('first')
  f:joined('first','Ann')
  c = f.ctl.clients.first
  attempts = {first={launch=c.launch,attempt=c.attempt,completed=true}}
  f.listeners = f.listeners .. listener(4445,11)
  f.connections = f.connections .. pair(10,11,4445,52110)
  f.connectionLookupSeconds = 2
  local ok, failure = f:tick(599,attempts)
  eq(ok,false,'ownership first proven after this attempt expires cannot pass')
  eq(failure,'first: second port connection timed out on port 4445')
end

local function ownerSampleTests()
  local function ready()
    local f = fixture()
    f:boot('first')
    f:joined('first','Ann')
    f.listeners = f.listeners .. listener(4445,11)
    return f
  end
  local f = ready()
  local game = 'ESTAB 0 0 127.0.0.1:52110 127.0.0.1:4445 users:(("game",pid=10,fd=7))\n'
  local queued = 'ESTAB 0 0 127.0.0.1:4445 127.0.0.1:52110\n'
  local good = f.connections
  f.connections = good .. game .. queued
  for _ = 1,100 do f:tick(1) end
  assert(not f.ctl.failed,'a peer row without an owner is not foreign: ' .. tostring(f.ctl.failed))
  eq(f.ctl.clients.first.verified,false)
  f.connections = good .. pair(10,11,4445,52110)
  f:tick()
  eq(f.ctl.clients.first.verified,true)
  f:tick(200)
  assert(not f.ctl.failed)

  f = ready()
  f.connections = f.connections .. game .. queued
  f:tick(599)
  assert(not f.ctl.failed)
  f:tick(1)
  assert(f.ctl.failed and f.ctl.failed:find('timed out',1,true),'an unowned peer never verifies')

  f = ready()
  good = f.connections
  f.connections = good .. pair(10,99,4445,52601)
  f:tick()
  assert(not f.ctl.failed)
  f.connections = good .. pair(10,11,4445,52110)
  f:tick()
  f.connections = good .. pair(10,99,4445,52601)
  f:tick()
  assert(not f.ctl.failed,'foreign samples must be consecutive')
  f:tick()
  assert(f.ctl.failed and f.ctl.failed:find('ownership failed',1,true),'two foreign samples in a row fail')
end

local function queryErrorTests()
  local f = fixture()
  f:boot('first')
  f:joined('first','Ann')
  f.listeners = f.listeners .. listener(4445,11)
  f.failSs = true
  f:tick(1)
  f:tick(1)
  f:tick(1)
  assert(not f.ctl.failed,'failed queries are not foreign owners: ' .. tostring(f.ctl.failed))
  f:tick(200)
  assert(not f.ctl.failed,'still inside the initial connection window: ' .. tostring(f.ctl.failed))
  f.failSs = false
  f.connections = f.connections .. pair(10,11,4445,52110)
  f:tick(1)
  eq(f.ctl.clients.first.verified,true)

  f = fixture()
  f:boot('first')
  f:joined('first','Ann')
  f.listeners = f.listeners .. listener(4445,11)
  f.failSs = true
  f:tick(599)
  assert(not f.ctl.failed,tostring(f.ctl.failed))
  f:tick(1)
  assert(f.ctl.failed and f.ctl.failed:find('timed out',1,true),'the window still ends it: ' .. tostring(f.ctl.failed))
end

local function gameCaptureTest()
  local f = fixture()
  f.ctl.suite, f.ctl.invocation = nil, nil
  f.ctl:start('first')
  assert(not f.ctl.failed, tostring(f.ctl.failed))
  eq(fsCommand({'find',f.roots.first,'-path','*screenshots*','-print'}),'')
  eq(f.ctl.clients.first.capture,nil)
  f = fixture()
  f.ctl:start('first')
  assert(f.ctl.clients.first.capture,'a suite run keeps its capture folder')
end

local function ownershipTests()
  local limits = {}
  local rows = {listen=serverListeners(4444,11), conn=pair(10,11,4444,52010)}
  local spy = {}
  function spy.run(argv, limit)
    limits[#limits + 1] = {argv[1], limit}
    if argv[1] == 'ss' then return true, argv[2] == '-ltunpH' and rows.listen or rows.conn end
    if argv[1] == 'systemctl' then return true, 'ActiveState=active\nMainPID=11\nControlGroup=/unit/x\n' end
    error('unexpected ' .. argv[1])
  end
  local own = ownership.new{sys=spy}
  eq(own:listener(4444),11)
  eq(own:connection(10,4444),11)
  eq(own:serverOk('unit',4444),true)
  for _, call in ipairs(limits) do eq(call[2],2,call[1] .. ' is bounded') end
  assert(#limits >= 4)
  rows.conn = ('ESTAB 0 0 127.0.0.1:52010 127.0.0.1:4445 users:(("game",pid=10,fd=7))\n'
    .. 'ESTAB 0 0 127.0.0.1:4445 127.0.0.1:52010\n')
  local peer, reason = own:connection(10,4445)
  assert(peer == nil and reason == 'incomplete','a peer row without an owner is incomplete, got ' .. tostring(reason))
  local hung = ownership.new{sys={run=function(argv, limit)
    if argv[1] == 'ss' or argv[1] == 'systemctl' then argv = {'sleep','30'} end
    return filesystem.run(argv, limit)
  end}}
  local started = filesystem.mono()
  local pid, err = hung:listener(4444)
  assert(pid == nil and err == 'cannot list listeners')
  assert(not hung:serverOk('unit',4444))
  assert(filesystem.mono() - started < 5,'hung commands are cut at their limit')

  local stubborn = ownership.new{sys={run=function(argv, limit, grace)
    if argv[1] == 'ss' then argv = {'sh','-c','trap "" TERM; sleep 30'} end
    return filesystem.run(argv, limit, grace)
  end}}
  started = filesystem.mono()
  pid, err = stubborn:listener(4444)
  assert(pid == nil and err == 'cannot list listeners')
  local spent = filesystem.mono() - started
  assert(spent < 3,'a command that ignores TERM is killed after the limit plus a short grace: ' .. spent)

  local f = fixture()
  f:boot('first')
  f:joined('first','Ann')
  f.ctl.ownership = stubborn
  started = filesystem.mono()
  f:tick(1)
  spent = filesystem.mono() - started
  assert(spent < 6,'a whole tick of hung ownership queries fits the 10 s lease: ' .. spent)
end

local function round4Tests()
  local cases = {}
  local function case(name, fn) cases[#cases + 1] = {name = name, fn = fn} end

  local function verified()
    local f = fixture()
    f:boot('first')
    f:joined('first','Ann')
    f.listeners = f.listeners .. listener(4445,11)
    f.connections = f.connections .. pair(10,11,4445,52110)
    f:tick()
    eq(f.ctl.clients.first.verified,true)
    return f
  end
  local good = pair(10,11,4444,52010) .. pair(20,21,4446,52020) .. pair(30,31,4448,52030)
  local foreign = good .. pair(10,99,4445,52601)

  case('a failed query leaves the pending foreign sample', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    eq(f.ctl.clients.first.badSamples,1)
    f.failSs = true
    f:tick(1)
    assert(not f.ctl.failed,tostring(f.ctl.failed))
    eq(f.ctl.clients.first.badSamples,1,'a failed query neither clears nor increments')
    f.failSs = false
    f.connections = good .. pair(10,11,4445,52110)
    f:tick()
    eq(f.ctl.clients.first.badSamples,0,'a clean positive sample clears it')
  end)

  case('a foreign sample, a failed query and a foreign sample fail', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    f.failSs = true
    f:tick(1)
    f.failSs = false
    f:tick()
    assert(f.ctl.failed and f.ctl.failed:find('ownership failed',1,true),'two foreign samples around a failed query count')
  end)

  case('an incomplete row leaves the pending foreign sample', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    f.connections = good .. 'ESTAB 0 0 127.0.0.1:52110 127.0.0.1:4445 users:(("game",pid=10,fd=7))\n'
      .. 'ESTAB 0 0 127.0.0.1:4445 127.0.0.1:52110\n'
    f:tick()
    eq(f.ctl.clients.first.badSamples,1)
  end)

  case('a known foreign peer next to an incomplete row leaves the pending foreign sample', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    eq(f.ctl.clients.first.badSamples,1)
    f.connections = foreign .. 'ESTAB 0 0 127.0.0.1:52777 127.0.0.1:4445 users:(("game",pid=10,fd=8))\n'
      .. 'ESTAB 0 0 127.0.0.1:4445 127.0.0.1:52777\n'
    f:tick()
    assert(not f.ctl.failed,'an incomplete sample is not a second foreign sample: ' .. tostring(f.ctl.failed))
    eq(f.ctl.clients.first.badSamples,1)
  end)

  case('expected and foreign peers next to an unowned reverse row are incomplete', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    eq(f.ctl.clients.first.badSamples,1)
    f.connections = foreign .. pair(10,11,4445,52110) .. 'ESTAB 0 0 127.0.0.1:52777 127.0.0.1:4445 users:(("game",pid=10,fd=8))\n'
      .. 'ESTAB 0 0 127.0.0.1:4445 127.0.0.1:52777\n'
    f:tick()
    assert(not f.ctl.failed,'an incomplete sample with several owners is not foreign: ' .. tostring(f.ctl.failed))
    eq(f.ctl.clients.first.badSamples,1)
  end)

  case('clearing a pending foreign sample records when it was cleared', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    f.connections = good .. pair(10,11,4445,52110)
    f.connectionLookupSeconds = 2
    local expectedClearance = f.time + 3 + f.connectionLookupSeconds
    f:tick(3)
    eq(f.ctl.clients.first.badSamples,0)
    eq(f.ctl.clients.first.clearedAt,expectedClearance)
  end)

  case('an unowned listener row leaves the pending foreign sample', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    f.listeners = f.listeners .. 'tcp LISTEN 0 4096 0.0.0.0:4445 0.0.0.0:*\n'
    f:tick()
    assert(not f.ctl.failed,'an unowned listener row is not a foreign sample: ' .. tostring(f.ctl.failed))
    eq(f.ctl.clients.first.badSamples,1)
  end)

  case('no connection row leaves the pending foreign sample', function()
    local f = verified()
    f.connections = foreign
    f:tick()
    f.connections = good
    f:tick()
    eq(f.ctl.clients.first.badSamples,1)
  end)

  local function three()
    local f = fixture('{"first":"own","second":"extra","third":"extra"}')
    f:boot('first')
    f:boot('second')
    f:boot('third')
    f:joined('first','Ann')
    f:joined('second','Bob')
    f:joined('third','Cat')
    return f
  end

  case('one port-owner snapshot per tick', function()
    local f = three()
    local before = f.ssCalls
    f:tick(1)
    local used = f.ssCalls - before
    assert(used >= 1 and used <= 2,'ss runs at most twice per tick, ran ' .. used)
    f.listeners = f.listeners .. listener(4445,11)
    f.connections = f.connections .. pair(10,11,4445,52110)
    f:tick(1)
    eq(f.ctl.clients.first.verified,true,'a later tick sees fresh rows')
  end)

  case('heartbeats are stamped when published', function()
    local f = three()
    f.hangSs = true
    f.ctl.sys.now = filesystem.now
    local before, started = f.ssCalls, filesystem.now()
    f.ctl:tick()
    local finished = filesystem.now()
    local used = f.ssCalls - before
    assert(used <= 2,'ss ran ' .. used .. ' times in a tick')
    assert(finished - started < 8,'a tick of hung queries: ' .. (finished - started))
    for _, role in ipairs({'first','second','third'}) do
      local age = finished - f:box(role).heartbeat
      assert(age < 6,role .. ' heartbeat is ' .. age .. ' s older than its publish time')
    end
  end)

  local failures = {}
  for _, item in ipairs(cases) do
    local ok, err = pcall(item.fn)
    if not ok then failures[#failures + 1] = item.name .. ': ' .. tostring(err) end
  end
  assert(#failures == 0,table.concat(failures,'\n'))
end

local function expiryTests()
  local f = fixture('{"first":"own","second":"extra"}')
  f.ctl:start('first')
  eq(f:join('first').expires,f.epoch + 300)
  eq(f.ctl.clients.first.job.startedMono,0)
  f.ctl:start('second')
  f:tick(3)
  eq(f:join('second').expires,0)
end

roleTests()
tmp = fsCommand({'mktemp','-d'}):match('^([^\n]+)')
local ok, err = xpcall(function()
  authTests()
  managedOwnershipTests()
  goTests()
  failureTests()
  lifecycleTests()
  leaveAndAttemptTests()
  ownRestartTest()
  failOutstandingRequests()
  testAccountLauncherLog()
  completedRoleTests()
  restartEvidenceTest()
  completedRejoinTest()
  barrierTests()
  captureTests()
  linkTests()
  coldMapOwnershipTests()
  ownershipWaitTests()
  ownerSampleTests()
  queryErrorTests()
  gameCaptureTest()
  ownershipTests()
  expiryTests()
  round4Tests()
end,debug.traceback)
fsCommand({'rm','-rf','--',tmp})
assert(ok,err)
print('conductor client checks passed')
