local joinkit = require('arcadePlaytest/joinkit')
local mailbox = require('arcadePlaytest/mailbox')
local multi = require('arcadePlaytest/multi')
local M = {}
local joinPath = 'settings/arcade-playtest/join.json'
local mailboxPath = 'settings/arcade-playtest/mailbox.json'
local status = {phase='idle', attempt=1, player='', session=false, part='none', ready=false}
local req, box, null
local initialized, dirty, ended = false, false, false
local phaseAt, nextRetry, lastFps, frameCount, frameTime
local authMode, consentAccepted, nextConsentCheck, consentOpened
local triedLogin, joinRequested = false, false
local handoff, handoffPoll, handoffRevoked = false, nil, false
local sessionMatched, pumpRevoked, leftWhileFailed = false, false, false

local function now()
  if type(socket) == 'table' and type(socket.gettime) == 'function' then return socket.gettime() end
  return os.time()
end

local function set(field, value)
  if status[field] ~= value then status[field], dirty = value, true end
end

local function publish()
  if dirty then
    box:writeStatus(status)
    dirty = false
  end
end

local function pump(action, port)
  if action == 'arm' and not extensions.arcadePlaytestPump then extensions.load('arcadePlaytestPump') end
  if extensions.arcadePlaytestPump then extensions.arcadePlaytestPump[action](port) end
end

local function phase(name, detail)
  phaseAt = now()
  if name == 'failed' or name == 'lost' then pump('disarm') end
  set('phase', name)
  set('detail', detail)
  publish()
  log((name == 'refused' or name == 'failed') and 'E' or 'I', 'arcade-kit', detail and name .. ': ' .. detail or name)
end

local function onRequestedServer(net)
  if not (net and net.isMPSession and net.isMPSession()) then return false end
  local server = net.getCurrentServer and net.getCurrentServer()
  return type(server) == 'table' and server.ip == '127.0.0.1' and tonumber(server.port) == req.serverPort
end

function M.pumpAllowed()
  return box ~= nil and not ended and (status.phase == 'joining' or status.phase == 'joined')
    and not handoffRevoked and not pumpRevoked and (handoff or box:leaseOk()) and not box:over()
    and onRequestedServer(MPCoreNetwork)
end

function M.identity()
  return {run=req and req.run, launch=req and req.launch, role=req and req.role, phase=status.phase, player=status.player}
end

local function initialize()
  initialized = true
  local raw = readFile(joinPath)
  if not raw then return end
  local marker = jsonDecode('{"value":null}')
  null = type(marker) == 'table' and marker.value or nil
  local value = jsonDecode(raw)
  req = type(value) == 'table' and value or {}
  for _, field in ipairs({'suite', 'invocation', 'resumeAt'}) do
    if req[field] == null then req[field] = nil end
  end
  status.server, status.fps = null, null
  box = mailbox.new({read=readFile, write=writeFile, encode=jsonEncode, decode=jsonDecode, now=now,
    exists=function(path) return FS ~= nil and type(FS.fileExists) == 'function' and FS:fileExists(path) == true end}, req)
  box:poll()
  local port = settings.getValue('launcherPort')
  local ok, why = joinkit.validate(req, {
    now=now(), args=Engine.getStartingArgs(), launcherIp=settings.getValue('launcherIp'),
    launcherPort=tonumber(port), leaseOk=box:leaseOk()
  })
  if port ~= nil and not tonumber(port) then ok, why = false, 'launcherPort' end
  if not ok then phase('refused', why); return end
  authMode = joinkit.auth(req)
  log('I', 'arcade-kit', 'launch ' .. req.launch)
  set('part', req.suite and 'waiting' or 'none')
  phase('waitLauncher')
  nextRetry = phaseAt
end

local function currentRoute()
  local router = extensions.ui_router
  local current = router and router.getCurrent and router.getCurrent()
  return current and current.request and current.request.name
end

local function waitForPlayer(t, name, detail)
  if status.phase ~= name then phase(name, detail)
  elseif t - phaseAt >= 180 then phase('failed', detail .. ' Timed out waiting for the player.') end
  return true
end

local function onboarding(t, net)
  if not req.managed then return end
  if status.phase ~= 'waitLauncher' and status.phase ~= 'login' and status.phase ~= 'waitGo'
    and status.phase ~= 'firstDrive' and status.phase ~= 'consent' then return end
  local route = currentRoute()
  if type(route) == 'string' and
    (route == 'firstDrive' or route:match('^firstDrive%.') or route == 'onboarding' or route == 'legal.onlineFeatures') then
    return waitForPlayer(t, 'firstDrive', 'Complete or skip BeamNG First Drive and its setup prompts in the playtest window.')
  end
  if status.phase == 'firstDrive' then phase('waitLauncher'); nextRetry = t end
  if net and net.isLauncherConnected() and consentAccepted ~= true then
    if MPConfig and type(MPConfig.getConfig) == 'function' and t >= (nextConsentCheck or 0) then
      nextConsentCheck = t + 1
      local ok, config = pcall(MPConfig.getConfig)
      if ok then consentAccepted = type(config) == 'table' and config.tos == true end
    end
    if consentAccepted == nil then
      if t - phaseAt >= 180 then phase('failed', 'BeamMP startup timed out. Check Multiplayer in the playtest window.') end
      return true
    end
  end
  if consentAccepted == false then
    local router, routes = extensions.ui_router, extensions.ui_router_routeManager
    if route == 'menu' and not consentOpened and router and router.navigate and
      routes and routes.getRoute and routes.getRoute('menu.beammp') then
      consentOpened = true
      pcall(router.navigate, 'menu.beammp', {})
    end
    return waitForPlayer(t, 'consent', 'Review the terms and rules in the BeamMP menu of the playtest window.')
  end
  if status.phase == 'consent' then phase('waitLauncher'); nextRetry = t end
end

local function launcherAuth(net)
  local auth = net and net.isLauncherConnected() and net.getAuthResult()
  if type(auth) ~= 'table' or (auth.success ~= true and auth.Auth ~= 1) then return end
  local id = tonumber(auth.id)
  if id and id > 0 and id < math.huge and id % 1 == 0 then return 'account' end
  return 'guest'
end

local function prepare(t, net)
  if onboarding(t, net) then return end
  if status.phase == 'waitLauncher' then
    if t - phaseAt >= 180 then phase('failed', 'launcher timed out')
    elseif net and net.isLauncherConnected() then phase('login')
    elseif net and t >= nextRetry then
      nextRetry = t + 5
      net.connectToLauncher(true)
    end
  end
  if status.phase == 'login' then
    local auth = launcherAuth(net)
    if auth == authMode then phase('waitGo')
    elseif auth == 'account' then phase('failed', 'Guest authentication required, but the launcher signed in to an account.')
    elseif not auth and net and authMode == 'guest' and not triedLogin then
      triedLogin = true
      net.login()
    end
    if status.phase == 'login' and t - phaseAt >= 30 then
      if authMode == 'account' then
        local help = req.managed and 'Sign in to BeamMP in the managed playtest profile and retry.'
          or 'Sign in to BeamMP in the playtest window and retry.'
        phase('failed', 'Account authentication timed out. ' .. help)
      else phase('failed', 'Guest authentication timed out. Check the BeamMP Launcher connection and retry.') end
    end
  end
  if status.phase ~= 'waitGo' then return end
  joinRequested = joinRequested or not req.late or box:joinNow()
  if joinRequested and net and box:goFor(status.attempt) then
    if launcherAuth(net) ~= authMode then phase('login'); return end
    phase('joining')
    net.connectToServer('127.0.0.1', req.serverPort, req.serverName, true)
    pump('arm', req.serverPort)
    if req.once then FS:removeFile(joinPath) end
  end
end

local function observe(net)
  local session = net ~= nil and net.isMPSession ~= nil and net.isMPSession() == true
  local server = session and net.getCurrentServer()
  local matches = server and server.ip == '127.0.0.1' and tonumber(server.port) == req.serverPort
  set('session', session)
  set('server', matches and '127.0.0.1:' .. req.serverPort or null)
  if sessionMatched and not matches and not pumpRevoked then
    pumpRevoked = true
    pump('disarm')
  end
  if matches then
    sessionMatched = true
    if status.phase == 'joining' then
      phase('joined')
      lastFps, frameCount, frameTime = phaseAt, 0, 0
    end
    if status.player == '' and MPConfig then set('player', MPConfig.getNickname() or '') end
  end
end

local function progress()
  local p = extensions.arcadePlaytest.progress()
  set('ready', p.firstDone)
  if not p.running then set('part', 'done') end
end

local function stopPart(reason)
  if status.part == 'running' then
    extensions.arcadePlaytest.stop(reason)
    progress()
  elseif status.part == 'waiting' then
    box:writeOutcome({invocation=req.invocation, outcome='stopped', reason=reason})
    set('part', 'done')
  end
end

local function updatePart()
  if status.part == 'waiting' and status.phase ~= 'left' then
    local start = req.start == 'synced' and status.phase == 'joined' and box:startNow()
    if start or (req.start ~= 'synced' and extensions.isExtensionLoaded(req.start)) then
      local started, err = extensions.arcadePlaytest.run(req.suite, {
        invocation=req.invocation, run=req.run, launch=req.launch, from=req.resumeAt,
        defaults={step=120, ask=300},
        context=multi.context(box, {run=req.run, launch=req.launch, role=req.role, own=req.kind == 'own'})
      })
      if not started then
        stopPart(err)
        phase('failed', err)
        return
      end
      set('part', 'running')
      extensions.arcadePlaytest.onUpdate(0)
    end
  end
  if status.part == 'running' then progress() end
end

local function handoffOffered()
  local raw = readFile(mailboxPath)
  if not raw or raw == '' then return false end
  local ok, value = pcall(jsonDecode, raw)
  return ok and type(value) == 'table' and value.run == req.run and value.launch == req.launch
    and value.handoff == true and value.over ~= true
end

local function endHandoff(reason)
  if not handoff then return end
  handoff, handoffRevoked = false, true
  pump('disarm')
  log('I', 'arcade-kit', 'handoff ended: ' .. reason)
end

local function updateHandoff(t)
  if ended or handoffRevoked or status.phase ~= 'joined' then return end
  if handoffPoll and t - handoffPoll < 0.5 then return end
  handoffPoll = t
  local offered = handoffOffered()
  if offered and not handoff then
    stopPart('handoff')
    handoff = true
    log('I', 'arcade-kit', 'handoff')
  elseif handoff and not offered then
    endHandoff('mailbox changed')
  elseif handoff and req.once then
    local join = readFile(joinPath)
    if join and join ~= '' then endHandoff('new join request') end
  end
end

local function update(dt)
  local t, net = now(), MPCoreNetwork
  box:poll()
  if box:over() and not ended then pump('disarm'); stopPart('over'); ended = true end
  if not ended then prepare(t, net) end
  if status.phase ~= 'joining' and status.phase ~= 'joined' and status.phase ~= 'left' then return end
  updateHandoff(t)
  if not ended and not handoff and not box:leaseOk() then
    stopPart('lease')
    phase('lost', 'conductor lost')
    return
  end
  if net and box:leaveNow() and status.phase ~= 'left' then
    pump('disarm')
    net.leaveServer(false)
    phase('left')
  end
  observe(net)
  if handoff and (status.session ~= true or status.server == null) then endHandoff('session ended') end
  if not ended then updatePart() end
  if status.phase == 'joined' and dt and dt > 0 then
    frameCount, frameTime = frameCount + 1, frameTime + dt
    if t - lastFps >= 5 then
      set('fps', frameCount / frameTime)
      dirty = true
      lastFps, frameCount, frameTime = t, 0, 0
    end
  end
end

local function updateFailed()
  box:poll()
  local net = MPCoreNetwork
  if not net then return end
  local session = (net.isMPSession and net.isMPSession()) == true
  local matches = onRequestedServer(net)
  set('session', session)
  set('server', matches and '127.0.0.1:' .. req.serverPort or null)
  if req.kind == 'own' and not leftWhileFailed and box:leaveNow() and matches then
    leftWhileFailed = true
    pump('disarm')
    net.leaveServer(false)
    set('session', false)
    set('server', null)
  end
end

function M.onUpdate(dtReal)
  if not initialized then initialize() end
  if box and status.phase == 'failed' then updateFailed()
  elseif box and status.phase ~= 'refused' and status.phase ~= 'lost' then update(dtReal) end
  publish()
end

return M
