local M = {}

local function equal(a, b)
  if a == b then return true end
  if type(a) ~= 'table' or type(b) ~= 'table' then return false end
  for k, v in pairs(a) do
    if not equal(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

function M.context(mailbox, info)
  return function(ctx, api)
    ctx.run, ctx.launch, ctx.role, ctx.isOwn = info.run, info.launch, info.role, info.own
    ctx.result = api.result
    ctx.request = function(kind, role, opts)
      if kind ~= 'join' and kind ~= 'leave' and kind ~= 'rejoin' then
        error('unknown request kind: ' .. tostring(kind), 0)
      end
      return mailbox:append({kind=kind, role=role, opts=opts})
    end
    ctx.signal = function(name) return mailbox:append({kind='signal', name=name}) end
    ctx.requestState = function(id) return mailbox:requestState(id) end
    ctx.signaled = function(role, name) return mailbox:signaled(role, name) end
    local pending = {}
    ctx.store = {}
    function ctx.store.set(key, value)
      local id = mailbox:append({kind='store', key=key, value=value})
      pending[key] = {id=id, value=value}
    end
    function ctx.store.get(key)
      local value = mailbox:store()[key]
      local write = pending[key]
      if write then
        if not equal(write.value, value) and not mailbox:requestState(write.id) then
          return write.value
        end
        pending[key] = nil
      end
      return value
    end
  end
end

function M.install(h)
  function h.input(name, action)
    return h.action(name, function(ctx)
      if core_input_actionFilter.isActionBlocked(action) then error('blocked: ' .. action, 0) end
      local evt = core_input_actions.getActiveActions()[action]
      if not evt then error('unknown action: ' .. action, 0) end
      if not evt.onDown then error('no onDown: ' .. action, 0) end
      local vehicle = be:getPlayerVehicleID(0)
      if (not evt.ctx or evt.ctx == 'vlua') and not scenetree.findObject(vehicle) then
        error('no player vehicle: ' .. action, 0)
      end
      if core_input_actions.executeCommand(evt, 1, vehicle, 0) == 0 then
        error('could not dispatch: ' .. action, 0)
      end
      ctx.pass(name)
    end)
  end
  local shotRun, shotLaunch
  local counter = 0
  function h.look(name, question)
    local key = {}
    return {name=name, timeout=15, enter=function(ctx)
      if shotRun ~= ctx.run or shotLaunch ~= ctx.launch then
        shotRun, shotLaunch, counter = ctx.run, ctx.launch, 0
      end
      counter = counter + 1
      local stem = string.format('screenshots/arcade-playtest/%s/%s-%d', ctx.run, ctx.launch, counter)
      local id = require('screenshot').createScreenshotTracked({filename=stem, writeJPG=false, superSampling=1})
      if not id or id == 0 then error('could not start screenshot', 0) end
      ctx.state[key] = {id=id, path=stem .. '.png'}
    end, poll=function(ctx)
      local shot = ctx.state[key]
      local completion = require('screenshot').getScreenshotCompletion(shot.id)
      if not completion then return end
      if completion.phase ~= 'done' or completion.result ~= 0 then
        error('screenshot failed: ' .. tostring(completion.result), 0)
      end
      ctx.result('look', name, question, {shot=shot.path})
      return true
    end}
  end
  local ask = h.ask
  function h.ask(...)
    local step = ask(...)
    step.enter = function(ctx)
      if ctx.isOwn == false then error('no person at this client', 0) end
    end
    return step
  end
  function h.on(role, step)
    local wrapped = {}
    for k, v in pairs(step) do wrapped[k] = v end
    wrapped.enter = function(ctx)
      if ctx.role == role and step.enter then return step.enter(ctx) end
    end
    wrapped.poll = function(ctx)
      if ctx.role ~= role or not step.poll then return true end
      return step.poll(ctx)
    end
    return wrapped
  end
  function h.request(name, kind, role, opts, timeout)
    local idKey = {}
    return {name=name, timeout=timeout or 240, enter=function(ctx)
      ctx.state[idKey] = ctx.request(kind, role, opts)
    end, poll=function(ctx)
      local reply = ctx.requestState(ctx.state[idKey])
      if reply and reply.state == 'failed' then error(reply.error, 0) end
      if reply and reply.state == 'done' then ctx.pass(name) return true end
    end}
  end
  function h.waitFor(name, role, signal, timeout)
    return {name=name, timeout=timeout, poll=function(ctx)
      if ctx.signaled(role, signal) then ctx.pass(name) return true end
    end}
  end
end

function M.missingRequired(meta, lines)
  local seen, missing = {}, {}
  for _, line in ipairs(lines) do
    if line.role and line.name and (line.kind == 'pass' or line.kind == 'fail') then
      seen[line.role] = seen[line.role] or {}
      seen[line.role][line.name] = true
    end
  end
  for role, names in pairs(meta.required or {}) do
    for _, name in ipairs(names) do
      if not (seen[role] and seen[role][name]) then
        missing[#missing+1] = role .. ': ' .. name
      end
    end
  end
  table.sort(missing)
  return missing
end

return M
