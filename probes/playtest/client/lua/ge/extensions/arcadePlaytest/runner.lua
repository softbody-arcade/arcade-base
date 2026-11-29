local M = {}
local helpers = {}
function helpers.wait(name, seconds)
  return {name=name, timeout=seconds, poll=function(c) if c.elapsed() >= seconds then return true end end}
end
function helpers.action(name, fn)
  return {name=name, enter=fn, poll=function() return true end}
end
function helpers.ask(name, question, timeout)
  return {name=name, timeout=timeout, question=question, poll=function(c) if c.answer then return true end end, onTimeout=function(c) c.skip(name, 'no answer') end, ask=true}
end
require('arcadePlaytest/multi').install(helpers)
M.helpers = helpers
function M.new(env)
  local r = {counts={pass=0,fail=0,skip=0}, running=false}
  local ctx, step, started, eventData, listeners, activeRun, cleaning
  local function status()
    local limit=step and tonumber(step.timeout)
    if limit and (limit~=limit or limit==math.huge or limit==-math.huge) then limit=nil end
    env.status({description=step and step.description, say=r.say, timeout=limit, remaining=limit and math.max(0,limit-(r.t-started)), reason=r.reason, reasonLine=r.reasonLine, suite=r.suite, step=step and step.name, index=r.index, total=#r.steps, counts=r.counts, question=step and not ctx.answer and step.question, last=r.last, running=r.running})
  end
  local function result(kind, name, detail, extra)
    if not r.running and not cleaning then return end
    r.last = kind:upper() .. ' ' .. tostring(name or '') .. (detail and detail ~= '' and ': ' .. tostring(detail) or '')
    if step and r.index==r.firstIndex and (kind=='pass' or kind=='fail' or kind=='skip' or kind=='look') then r.firstResult=true end
    if kind == 'pass' or kind == 'fail' or kind == 'skip' then
      r.counts[kind] = r.counts[kind] + 1
      local failed = kind=='fail' or kind=='skip'
      r.reason = failed and detail or nil; r.reasonLine = failed and r.last or nil
    end
    env.line(r.last, env.now and {at=env.now(),kind=kind,name=name,detail=detail,shot=extra and extra.shot} or nil); status()
  end
  local function finish(completed, reason)
    if not r.running then return end
    r.running=false; cleaning=true
    r.outcome=completed and 'completed' or 'stopped'; r.stopReason=reason
    if r.steps.cleanup then local ok,err=pcall(r.steps.cleanup,ctx); if not ok then r.outcome='stopped'; r.stopReason='cleanup'; result('fail','suite cleanup',err) end end
    cleaning=false
    for e in pairs(listeners) do env.remove(e) end
    step=nil; r.say=nil
    r.last=string.format('Summary: %d PASS, %d FAIL, %d SKIP',r.counts.pass,r.counts.fail,r.counts.skip)
    env.line(r.last, env.now and {at=env.now(),kind='summary',name=r.last} or nil); env.toast(r.last); status()
  end
  function r:start(suite, steps, opts)
    opts=opts or {}
    if cleaning then return false end
    if self.running then finish(false,'stop') end
    self.suite=suite; self.steps=steps; self.index=0; self.t=0; self.counts={pass=0,fail=0,skip=0}; self.running=true; self.last=nil; self.say=nil; self.reason=nil; self.reasonLine=nil
    self.outcome=nil; self.stopReason=nil; self.firstDone=false; self.firstIndex=nil; self.firstResult=false
    eventData={}; listeners={}; step=nil; started=0
    if opts.defaults then for _,s in ipairs(steps) do if type(s)=='table' and s.timeout==nil then s.timeout=s.ask and opts.defaults.ask or opts.defaults.step end end end
    ctx={state={},t=0}; local runCtx=ctx; activeRun=runCtx
    local function args(a,b,c) if a == runCtx then return b,c end return a,b end
    for _, kind in ipairs({'pass','fail','skip'}) do ctx[kind]=function(a,b,c) local n,d=args(a,b,c); if activeRun==runCtx then result(kind,n,d) end end end
    ctx.check=function(a,b,c,d) local n,ok,detail; if a==runCtx then n,ok,detail=b,c,d else n,ok,detail=a,b,c end; if activeRun==runCtx then result(ok and 'pass' or 'fail',n,detail) end end
    ctx.note=function(a,b) local n=args(a,b); if activeRun==runCtx then result('note',n) end end
    ctx.say=function(a,b) local n=args(a,b); if n~=nil and n~=self.say and activeRun==runCtx and (self.running or cleaning) then self.say=n; result('note',n) end end
    ctx.elapsed=function() return self.t-started end
    ctx.send=function(a,b,c) local e,p=args(a,b,c); if activeRun==runCtx and (self.running or cleaning) then env.send(e,p) end end
    ctx.toast=function(a,b,c) local t,ttl=args(a,b,c); if activeRun==runCtx and (self.running or cleaning) then env.toast(t,ttl) end end
    local runEvents=eventData
    ctx.events=function(a,b) local e=args(a,b); runEvents[e]=runEvents[e] or {}; return runEvents[e] end
    ctx.listen=function(a,b,c)
      local e,fn=args(a,b,c)
      if not r.running or activeRun~=runCtx then return end
      if listeners[e] then if fn then table.insert(listeners[e],fn) end; return end
      local callbacks={}; listeners[e]=callbacks; if fn then callbacks[1]=fn end
      env.listen(e,function(payload)
        if not r.running or activeRun~=runCtx then return end
        local d=payload
        if type(payload)=='string' and payload:match('^%s*[%[{]') then local ok,v=pcall(env.decode,payload); if ok and type(v)=='table' then d=v end end
        runEvents[e]=runEvents[e] or {}; local events=runEvents[e]; events[#events+1]={at=self.t,data=d}
        for _,callback in ipairs(callbacks) do
          if not r.running or activeRun~=runCtx then break end
          local ok,err=pcall(callback,d); if not ok then result('fail',step and step.name or e,err) end
        end
      end)
    end
    if opts.context then opts.context(ctx,{result=function(kind,name,detail,extra) if activeRun==runCtx then result(kind,name,detail,extra) end end}) end
    if opts.from then
      local found
      for i,s in ipairs(steps) do if type(s)=='table' and s.name==opts.from then found=i; break end end
      if found then self.index=found-1 else result('fail','resume','no step '..opts.from); finish(false,'resume'); return false end
    end
    status()
    return true
  end
  local function advance()
    if r.firstResult and not step then r.firstDone=true end
    if r.index >= #r.steps then finish(true); return end
    r.index=r.index+1; r.firstIndex=r.firstIndex or r.index; step=r.steps[r.index]; ctx.answer=nil; r.say=nil
    if type(step)~='table' then step=nil; result('fail','step '..r.index,'invalid step'); if r.index==#r.steps then finish(true) end; return end
    started=r.t; status()
    local current=step
    if current.enter then
      local ok,err=pcall(current.enter,ctx)
      if not r.running or step~=current then return end
      if not ok then result('fail',current.name,err); if current.fatal then finish(false,'fatal') else step=nil end end
    end
  end
  function r:update(dt)
    if not self.running then return end
    self.t=self.t+dt; ctx.t=self.t
    if not step then advance(); if not self.running or not step then return end end
    local function deadline()
      local limit=tonumber(step.timeout)
      if step.timeout==nil or (limit and limit==limit and limit~=math.huge and limit~=-math.huge) then return true, limit end
      result('fail',step.name,'invalid timeout: '..tostring(step.timeout))
      if step.fatal then finish(false,'fatal') else step=nil; if self.index == #self.steps then finish(true) end end
      return false
    end
    if not deadline() then return end
    local current=step
    local ok,value=pcall(current.poll or function() return true end,ctx)
    if not self.running or step~=current then return end
    if not ok then result('fail',step.name,value); if step.fatal then finish(false,'fatal') else step=nil end; return end
    if value=='abort' then finish(false,'abort'); return elseif value==true then self.firstDone=true; step=nil; if self.index == #self.steps then finish(true) end; return end
    local valid,limit=deadline()
    if not valid then return end
    if limit and ctx.elapsed()>=limit then
      if not step.ask then result('fail',step.name,'timed out after '..limit..' s') end
      if step.onTimeout then local good,err=pcall(step.onTimeout,ctx); if not self.running or step~=current then return end; if not good then result('fail',step.name,err) end end
      if step.fatal then finish(false,'fatal') else step=nil; if self.index == #self.steps then finish(true) end end
    end
  end
  function r:answer(answer,note,index)
    if not self.running or not step or not step.ask or ctx.answer or (index~=nil and index~=self.index) or not ({pass=true,fail=true,skip=true})[answer] then return end
    ctx.answer=answer; result(answer,step.name,note); status()
  end
  function r:stop(reason) finish(false,reason or 'stop') end
  function r:progress() return {index=self.index or 0,total=self.steps and #self.steps or 0,running=self.running,outcome=self.outcome,firstDone=self.firstDone or (self.firstResult and not step) or false} end
  function r:finishing() return cleaning==true end
  function r:status() status() end
  return r
end
return M
