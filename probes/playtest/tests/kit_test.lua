local ge = 'probes/playtest/client/lua/ge/extensions/'
package.path = ge .. '?.lua;' .. package.path
local dir = 'settings/arcade-playtest/'
local null = {}
local function copy(v)
  if type(v) ~= 'table' or v == null then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end

local function client(kind)
  local c = {now=1000, files={}, handlers={}, logs={}, retries={}, logins=0, joins={}, leaves=0,
    loads={}, arms={}, disarms=0, modes={}, phases={}, auth={}, connected=false, session=false, nickname='', loaded={}, cleaned=0}
  c.req = {run='round', launch='launch1', role='driver', kind=kind or 'extra', launcherPort=4446,
    serverPort=30814, serverName='Test track', start='synced', late=false, once=true, expires=0,
    invocation=null, suite=null, resumeAt=null}
  c.args = {'-arcadeLaunch', 'launch1'}
  c.config = {launcherPort='4446'}
  c.box = {run='round', launch='launch1', heartbeat=c.now}
  local encoded = {}
  jsonEncode = function(v)
    encoded[#encoded+1] = copy(v)
    return tostring(#encoded)
  end
  jsonDecode = function(s)
    assert(s ~= 'null', 'BeamNG reads null only inside a JSON object or array')
    if s == '{"value":null}' then return {value=null} end
    return copy(encoded[tonumber(s or '')])
  end
  readFile = function(p) return c.files[p] end
  writeFile = function(p,s)
    c.files[p] = s
    if p == dir .. 'status.json' then table.insert(c.phases,jsonDecode(s).phase) end
  end
  jsonReadFile = function(p) return jsonDecode(readFile(p)) end
  FS = {removeFile=function(_,p) assert(p == dir .. 'join.json'); c.files[p] = nil end}
  Engine = {getStartingArgs=function() return c.args end}
  settings = {getValue=function(k) return c.config[k] end}
  os.time = function() return math.floor(c.now) end
  socket = {gettime=function() return c.now end}
  log = function(_,tag,s) if tag == 'arcade-kit' then table.insert(c.logs,s) end end
  MPCoreNetwork = {
    isLauncherConnected=function() return c.connected end,
    connectToLauncher=function(silent) assert(silent == true); table.insert(c.retries,c.now) end,
    login=function(...) assert(select('#',...) == 0); c.logins=c.logins+1 end,
    getAuthResult=function() return c.auth end,
    connectToServer=function(...) table.insert(c.joins,{...}) end,
    isMPSession=function() return c.session end,
    getCurrentServer=function() return c.server end,
    leaveServer=function(back) assert(back == false); c.leaves=c.leaves+1 end
  }
  MPConfig = {getNickname=function() return c.nickname end, getConfig=function() return c.beammpConfig end}
  guihooks = {trigger=function() end}
  ui_message = function() end
  AddEventHandler = function(e,f) c.handlers[e]=f end
  RemoveEventHandler = function(e) c.handlers[e]=nil end
  setExtensionUnloadMode = function(n,mode) c.modes[n]=mode end
  extensions = {
    load=function(name)
      table.insert(c.loads,name)
      extensions[name] = dofile(ge .. name .. '.lua')
      _G[name] = extensions[name]
      if name == 'arcadePlaytestPump' then
        local pump = extensions[name]
        local arm, disarm = pump.arm, pump.disarm
        pump.arm = function(port) table.insert(c.arms,port); c.armed=port; arm(port) end
        pump.disarm = function() c.disarms=c.disarms+1; c.armed=nil; disarm() end
      end
      if extensions[name].onExtensionLoaded then extensions[name].onExtensionLoaded() end
    end,
    isExtensionLoaded=function(name) return c.loaded[name] end,
    ui_router={getCurrent=function() return {request={name=c.route}} end}
  }
  package.preload['arcadePlaytest/suites/driving'] = function() return function(h)
    local steps = {
      h.action('listen', function(ctx)
        assert(ctx.run == 'round' and ctx.launch == 'launch1' and ctx.role == 'driver')
        assert(ctx.isOwn == (c.req.kind == 'own'))
        ctx.listen('joinedEvent', function(v) c.event=v end)
        ctx.signal('listening')
      end),
      h.ask('hold','Continue?')
    }
    steps.cleanup = function() c.cleaned=c.cleaned+1 end
    return steps
  end end
  function c:record(name) return jsonReadFile(dir .. name .. '.json') end
  function c:frame(delta, stale)
    self.now = self.now + (delta or 0)
    if not stale then self.box.heartbeat=self.now end
    writeFile(dir .. 'mailbox.json',jsonEncode(self.box))
    arcadePlaytest.onUpdate(0.025)
    arcadePlaytestKit.onUpdate(0.025,0.025,0.025)
  end
  function c:start()
    if self.req then writeFile(dir .. 'join.json', jsonEncode(self.req)) end
    dofile('probes/playtest/client/scripts/arcadePlaytest/modScript.lua')
    assert(self.modes.arcadePlaytest == 'manual' and self.modes.arcadePlaytestKit == 'manual')
    self:frame()
  end
  function c:phase() return arcadePlaytestKit.identity().phase end
  function c:untilPhase(phase)
    for _=1,6 do if self:phase() == phase then return end; self:frame() end
    assert(self:phase() == phase, 'expected ' .. phase .. ', got ' .. tostring(self:phase()))
  end
  function c:go()
    self.box.go = {attempt=1, ['until']=self.now+15}
    self:frame(0.5)
  end
  function c:matched()
    self.session=true
    self.server={ip='127.0.0.1',port='30814'}
    self:frame(0.5)
    self:untilPhase('joined')
  end
  function c:suite(start, name)
    self.req.suite=name or 'driving'; self.req.invocation='inv'; self.req.start=start
    self.connected=true; self.auth.success=true
    if self.req.kind == 'own' then self.auth.id=41 end
    self:start(); self:untilPhase('waitGo'); self:go()
  end
  return c
end

local c = client()
c.req=nil
MPCoreNetwork=setmetatable({}, {__index=function() error('network access while idle') end})
c:start(); c:frame(60); assert(c:phase() == 'idle' and #c.loads == 2 and #c.arms == 0 and not c.armed)
for _,change in ipairs({
  function(s) table.insert(s.args,'-mcpremote') end,
  function(s) s.req.expires=s.now end,
  function(s) s.args[2]='other' end,
  function(s) s.config.launcherIp='localhost' end,
  function(s) s.config.launcherPort='4444' end,
  function(s) s.req.role=42 end
}) do
  c=client(); change(c); c:start(); c:untilPhase('refused')
  assert(#c.loads == 2 and #c.retries == 0 and c.logins == 0 and #c.joins == 0 and #c.arms == 0 and not c.armed)
  assert(#c.logs > 0)
end

c=client(); c:start(); c:untilPhase('waitLauncher'); c:frame()
c:frame(4.99); assert(#c.retries == 1)
c:frame(0.01); c:frame(5)
assert(#c.retries == 3 and c.retries[1] == 1000 and c.retries[3] == 1010)
c.connected=true; c:untilPhase('login'); c:frame(); c:frame(1); assert(c.logins == 1)
c.auth.success=true; c:untilPhase('waitGo'); c:frame(1); assert(#c.joins == 0)
assert(not arcadePlaytestKit.pumpAllowed(), 'no pumping before the go')
c.box.go={attempt=1,['until']=c.now}; c:frame(0.5); assert(#c.joins == 0)
c.box.go={attempt=2,['until']=c.now+15}; c:frame(0.5); assert(#c.joins == 0)
c.box.launch='old'; c:go(); assert(#c.joins == 0)
assert(#c.arms == 0 and not c.armed and #c.loads == 2, 'pump stays untouched before a valid go')
c.box.launch='launch1'; c:go(); c:untilPhase('joining')
assert(not arcadePlaytestKit.pumpAllowed(), 'not before the session is on the requested server')
local args=c.joins[1]
assert(#c.joins == 1 and args[1]=='127.0.0.1' and args[2]==30814 and args[3]=='Test track' and args[4]==true)
assert(not c.files[dir .. 'join.json'])
assert(#c.arms == 1 and c.armed == 30814 and c.loads[3] == 'arcadePlaytestPump' and c.modes[extensions.arcadePlaytestPump] == 'manual')
c.session=true; c.server={ip='127.0.0.1',port=30815}; c:frame(); assert(c:phase() == 'joining')
assert(not arcadePlaytestKit.pumpAllowed(), 'a session on another port does not allow pumping')
c:matched(); assert(arcadePlaytestKit.pumpAllowed()); assert(c:record('status').player == '')
c.nickname='Guest'; c:frame()
local ident=arcadePlaytestKit.identity()
assert(ident.player=='Guest' and ident.run=='round' and ident.role=='driver' and ident.launch=='launch1')
local st=c:record('status')
assert(st.phase=='joined' and st.session and st.server=='127.0.0.1:30814' and st.attempt==1 and st.part=='none')
c:frame(5); st=c:record('status'); assert(st.fps > 0 and st.at == c.now)
assert(c.armed == 30814 and c.disarms == 0)
c.box.leaveNow=true; c:frame(0.5); c:untilPhase('left')
assert(c.armed == nil and c.disarms == 1)
assert(not arcadePlaytestKit.pumpAllowed(), 'not after leaving')
c.session=false; c:frame(0.5); assert(c.leaves==1 and c:record('status').session==false)

local function primary(auth)
  local player = client('own')
  player.req.managed = true
  player.req.auth = auth
  player.connected = true
  return player
end

c=primary('guest'); c.route='firstDrive'; c.beammpConfig={tos=true}; c:start()
c:untilPhase('firstDrive'); c:go(); assert(c.logins==0 and #c.joins==0)
assert(c:record('status').detail:find('First Drive',1,true))
c.route='menu'; c:frame(1); c:untilPhase('login'); assert(c.logins==1)
c.auth.success=true; c:untilPhase('joining')

c=primary('guest'); c.route='firstDrive.onboarding'; c:start(); c:untilPhase('firstDrive')
c:frame(180); c:untilPhase('failed')
assert(c:record('status').detail:find('First Drive',1,true) and c.logins==0)

c=primary('guest'); c:start(); c:untilPhase('consent'); c:go()
assert(c.logins==0 and #c.joins==0 and c:record('status').detail:find('terms',1,true))
c.beammpConfig={tos=true}; c:frame(1); c:untilPhase('login'); assert(c.logins==1)

c=primary('guest'); c.route='legal.onlineFeatures'
local opened = 0
extensions.ui_router_routeManager={getRoute=function(name) return name == 'menu.beammp' and {} or nil end}
extensions.ui_router.navigate=function(name) assert(name=='menu.beammp'); opened=opened+1 end
c:start(); c:untilPhase('firstDrive'); assert(opened==0)
c.route='menu'; c:frame(1); c:untilPhase('consent')
c:frame(1); assert(opened==1 and c.logins==0, 'open the BeamMP menu once and wait for consent')
c.beammpConfig={tos=true}; c:frame(1); c:untilPhase('login'); assert(c.logins==1)

c=primary('guest'); MPConfig.getConfig=nil; c:start(); c:go()
assert(c:phase()=='waitLauncher' and c.logins==0, 'unobservable setup must not authorize guest login')
c:frame(180); c:untilPhase('failed')
assert(c:record('status').detail:find('playtest window',1,true) and c.logins==0)

c=primary('account'); c.beammpConfig={tos=true}; c.auth={success=true,username='Guest'}
c:start(); c:untilPhase('login'); c:go(); assert(c.logins==0 and #c.joins==0)
c:frame(30); c:untilPhase('failed')
assert(c:record('status').detail:find('Sign in',1,true) and c.logins==0)

c=primary('account'); c.beammpConfig={tos=true}; c.auth={Auth=1,id=41}; c.req.late=true
c:start(); c:untilPhase('waitGo')
c.auth={success=true,username='Guest'}; c.box.joinNow=true; c:go()
assert(#c.joins==0 and c.logins==0, 'account auth must still match right before joining')

c=primary('guest'); c.beammpConfig={tos=true}; c.auth={Auth=1,id=41}
c:start(); c:untilPhase('failed'); assert(c.logins==0 and #c.joins==0)

for _,auth in ipairs({{success=true,id=41},{Auth=1,id=41},{}}) do
  c=client('own'); c.config.launcherPort=nil; c.req.launcherPort=4444
  c.auth=auth; c.connected=true; c:start()
  if next(auth) then c:untilPhase('waitGo') else
    c:untilPhase('login'); c:frame(29.99); assert(c:phase()=='login')
    c:frame(0.01); c:untilPhase('failed')
  end
  assert(c.logins==0)
end
c=client(); c:start(); c:untilPhase('waitLauncher')
c:frame(179.99); assert(c:phase()=='waitLauncher')
c:frame(0.01); c:untilPhase('failed')

c=client(); c.req.late=true; c.req.once=false; c.auth.Auth=1; c.connected=true
c:start(); c:untilPhase('waitGo'); c:go(); assert(#c.joins==0)
assert(table.concat(c.phases, ','):find('waitLauncher,login,waitGo',1,true), 'report each startup phase')
c.box.go=nil; c.box.joinNow=true; c:frame(0.5); assert(#c.joins==0)
c.box.joinNow=false; c:go(); assert(#c.joins==1 and c:record('join'))

c=client('own'); c:suite('synced'); c:matched()
assert(not c:record('meta') and c:record('status').part=='waiting')
c.box.startNow=true; c:frame(0.5); c:frame()
local meta=c:record('meta')
assert(meta.invocation=='inv' and meta.timeoutSum==420 and c.handlers.joinedEvent)
assert(c:record('status').ready and c:record('status').part=='running')
assert(arcadePlaytestKit.pumpAllowed())
c:frame(10.01,true); c:untilPhase('lost'); c:frame(1)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil)
local outcome=c:record('outcome')
assert(outcome.outcome=='stopped' and outcome.reason=='lease' and c.cleaned==1 and #c.joins==1)
assert(c.armed == nil and #c.arms == 1 and c.disarms >= 1)

c=client('own'); c:suite('copsAndRobbers'); assert(not c.handlers.joinedEvent)
c.loaded.copsAndRobbers=true; c:frame()
assert(c:phase()=='joining' and c.handlers.joinedEvent, 'listener must be installed on the extension-load frame')
assert(c.armed == 30814)
c.handlers.joinedEvent('first packet'); c:frame()
assert(c.event=='first packet' and c:record('status').ready and c.files[dir .. 'requests.jsonl'])
c:matched(); assert(c.armed == 30814)
assert(arcadePlaytestKit.pumpAllowed())
c.box.over=true; c:frame(0.5); assert(c.armed == nil and not arcadePlaytestKit.pumpAllowed(), 'over disarms the pump')
c.box.leaveNow=true; c:frame(0.5); c:frame()
assert(c:record('outcome').reason=='over' and c.cleaned==1 and c.leaves==1)

c=client('own'); c:suite('copsAndRobbers', 'missing_suite'); assert(c.armed == 30814)
c.loaded.copsAndRobbers=true; c:frame()
assert(c:phase()=='failed' and c.armed == nil and c.disarms >= 1 and not arcadePlaytestKit.pumpAllowed(), 'suite start failure while joining')
c=client('own'); c:suite('synced', 'missing_suite'); c:matched(); assert(c.armed == 30814 and arcadePlaytestKit.pumpAllowed())
c.box.startNow=true; c:frame(0.5)
assert(c:phase()=='failed' and c.armed == nil and not arcadePlaytestKit.pumpAllowed(), 'suite start failure after joined')
c:frame(1); assert(c.armed == nil)

local function joinedOwn()
  local own=client('own'); own.connected=true; own.auth.success=true; own.auth.id=41
  own:start(); own:untilPhase('waitGo'); own:go(); own:matched()
  assert(arcadePlaytestKit.pumpAllowed() and own.armed == 30814)
  return own
end
c=joinedOwn()
c:frame(10.01,true); c:untilPhase('lost'); assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'no handoff: the lease rules')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5)
c:frame(10.01,true); c:frame(0.6,true)
assert(c:phase()=='joined' and arcadePlaytestKit.pumpAllowed() and c.armed == 30814, 'handoff keeps the pump past the lease')
c:frame(120,true); assert(c:phase()=='joined' and arcadePlaytestKit.pumpAllowed() and c.armed == 30814)
c.server={ip='127.0.0.1',port='30999'}; c:frame(0.5,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a session on another server ends the handoff')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5); c:frame(11,true)
c.session=false; c.server=nil; c:frame(0.5,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'leaving ends the handoff')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5); c:frame(11,true)
writeFile(dir .. 'join.json', jsonEncode(c.req)); c:frame(0.5,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a new join request ends the handoff')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5); c:frame(11,true)
c.box.run='next-run'; c:frame(0.5,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a mailbox of another run ends the handoff')
c=joinedOwn()
c.box.handoff=true; c.box.launch='other'; c:frame(0.5)
c:frame(11,true); assert(not arcadePlaytestKit.pumpAllowed(), 'a handoff for another launch is ignored')
c=joinedOwn()
c.box.handoff=true; c.box.over=true; c:frame(0.5)
assert(not arcadePlaytestKit.pumpAllowed(), 'over is never a handoff')
c=client('own'); c:suite('synced'); c:matched()
c.box.startNow=true; c:frame(0.5); c:frame()
assert(c:record('status').part=='running')
c.box.handoff=true; c:frame(0.5); c:frame()
assert(c:record('outcome').reason=='handoff' and c.cleaned==1, 'a running part is stopped by the handoff')
c:frame(11,true); assert(arcadePlaytestKit.pumpAllowed() and c:phase()=='joined')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5); c:frame(2)
writeFile(dir .. 'join.json', jsonEncode(c.req)); c:frame(0.5)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a new join request during the final lease turns the pump off')
c.files[dir .. 'join.json']=nil
c:frame(0.5); c:frame(11,true); c:frame(5,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'the handoff stays revoked after the request is gone')
c=joinedOwn()
c.box.handoff=true; c:frame(0.5); c:frame(2)
c.session=false; c.server=nil; c:frame(0.5)
c.session=true; c.server={ip='127.0.0.1',port='30814'}; c:frame(0.5); c:frame(11,true)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a session that comes back does not revive the handoff')
c=joinedOwn()
c.session=false; c.server=nil; c:frame(0.5)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'the matched session ending ends the authorization')
c.session=true; c.server={ip='127.0.0.1',port='30814'}; c:frame(0.5)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'a session that comes back is not authorized again')
c=joinedOwn()
c.server={ip='127.0.0.1',port='30999'}; c:frame(0.5)
assert(not arcadePlaytestKit.pumpAllowed() and c.armed == nil, 'moving to another server ends the authorization')
local failed=client('own'); failed.req.suite='missing_suite'; failed.req.invocation='inv'; failed.req.start='synced'
failed.connected=true; failed.auth.success=true; failed.auth.id=41
failed:start(); failed:untilPhase('waitGo'); failed:go(); failed:matched()
failed.box.startNow=true; failed:frame(0.5)
assert(failed:phase()=='failed' and failed.leaves==0)
failed.box.leaveNow=true; failed:frame(0.5)
assert(failed:phase()=='failed' and failed.leaves==1, 'a failed own kit still leaves the server on leaveNow')
failed:frame(0.5); failed:frame(0.5)
assert(failed.leaves==1 and failed:phase()=='failed' and not arcadePlaytestKit.pumpAllowed(), 'it leaves once and stays failed')
local other=client('own'); other.req.suite='missing_suite'; other.req.invocation='inv'; other.req.start='synced'
other.connected=true; other.auth.success=true; other.auth.id=41
other:start(); other:untilPhase('waitGo'); other:go(); other:matched()
other.box.startNow=true; other:frame(0.5)
assert(other:phase()=='failed')
other.server={ip='127.0.0.1',port='30999'}; other:frame(0.5)
other.box.leaveNow=true; other:frame(0.5)
assert(other.leaves==0, 'a failed own kit does not leave a session on another port')
local seen=other:record('status')
assert(seen.session==true and seen.server~='127.0.0.1:30814', 'the observed session is published')
other.server={ip='localhost',port='30814'}; other:frame(0.5)
assert(other.leaves==0, 'nor another host on the same port')
other.server={ip='127.0.0.1',port='30814'}; other:frame(0.5)
assert(other.leaves==1 and other:record('status').session==false, 'it leaves once the session is exactly the requested one')
local extraFailed=client('extra'); extraFailed.req.suite='missing_suite'; extraFailed.req.invocation='inv'
extraFailed.connected=true; extraFailed.auth.success=true
extraFailed:start(); extraFailed:untilPhase('waitGo'); extraFailed:go(); extraFailed:matched()
extraFailed.box.startNow=true; extraFailed:frame(0.5)
assert(extraFailed:phase()=='failed')
extraFailed.box.leaveNow=true; extraFailed:frame(0.5)
assert(extraFailed.leaves==0, 'only the own client leaves while failed')
local bare=client('own'); bare.req.suite='missing_suite'; bare.req.invocation='inv'; bare.req.start='synced'
bare.connected=true; bare.auth.success=true; bare.auth.id=41
bare:start(); bare:untilPhase('waitGo'); bare:go(); bare:matched()
bare.box.startNow=true; bare:frame(0.5)
assert(bare:phase()=='failed')
MPCoreNetwork.isMPSession=nil
bare.box.leaveNow=true; bare:frame(0.5)
assert(bare:phase()=='failed' and bare.leaves==0, 'a failed own kit without isMPSession neither errors nor leaves')
print('client kit tests passed')
