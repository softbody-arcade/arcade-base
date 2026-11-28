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
M.helpers = helpers
function M.new(env)
  local r = {counts={pass=0,fail=0,skip=0}, running=false}
  local ctx, step, started, eventData, listeners
  local function status()
    env.status({suite=r.suite, step=step and step.name, index=r.index, total=#r.steps, counts=r.counts, question=step and not ctx.answer and step.question, last=r.last, running=r.running})
  end
  local function result(kind, name, detail)
    if kind ~= 'note' then r.counts[kind] = r.counts[kind] + 1 end
    r.last = kind:upper() .. ' ' .. tostring(name or '') .. (detail and detail ~= '' and ': ' .. tostring(detail) or '')
    env.line(r.last); status()
  end
  local function finish()
    if not r.running then return end
    r.running=false
    if r.steps.cleanup then local ok,err=pcall(r.steps.cleanup,ctx); if not ok then result('fail','suite cleanup',err) end end
    for e in pairs(listeners) do env.remove(e) end
    step=nil
    r.last=string.format('Summary: %d PASS, %d FAIL, %d SKIP',r.counts.pass,r.counts.fail,r.counts.skip)
    env.line(r.last); env.toast(r.last); status()
  end
  function r:start(suite, steps)
    if self.running then finish() end
    self.suite=suite; self.steps=steps; self.index=0; self.t=0; self.counts={pass=0,fail=0,skip=0}; self.running=true; self.last=nil
    eventData={}; listeners={}; step=nil
    ctx={state={},t=0}
    local function args(a,b,c) if a == ctx then return b,c end return a,b end
    for _, kind in ipairs({'pass','fail','skip'}) do ctx[kind]=function(a,b,c) local n,d=args(a,b,c); result(kind,n,d) end end
    ctx.check=function(a,b,c,d) local n,ok,detail; if a==ctx then n,ok,detail=b,c,d else n,ok,detail=a,b,c end; result(ok and 'pass' or 'fail',n,detail) end
    ctx.note=function(a,b) local n=args(a,b); result('note',n) end
    ctx.elapsed=function() return self.t-started end
    ctx.send=function(a,b,c) local e,p=args(a,b,c); env.send(e,p) end
    ctx.toast=function(a,b,c) local t,ttl=args(a,b,c); env.toast(t,ttl) end
    ctx.events=function(a,b) local e=args(a,b); eventData[e]=eventData[e] or {}; return eventData[e] end
    ctx.listen=function(a,b,c) local e,fn=args(a,b,c); listeners[e]=true; env.listen(e,function(payload)
      local d=payload; if type(payload)=='string' then local ok,v=pcall(env.decode,payload); if ok and type(v)=='table' then d=v end end
      local events=ctx.events(e); events[#events+1]={at=self.t,data=d}
      if fn then local ok,err=pcall(fn,d); if not ok then result('fail',step and step.name or e,err) end end
    end) end
    status()
  end
  local function advance()
    r.index=r.index+1; step=r.steps[r.index]; ctx.answer=nil
    if not step then finish(); return end
    started=r.t; status()
    if step.enter then local ok,err=pcall(step.enter,ctx); if not ok then result('fail',step.name,err); if step.fatal then finish() else step=nil end end end
  end
  function r:update(dt)
    if not self.running then return end
    self.t=self.t+dt; ctx.t=self.t
    if not step then advance(); if not self.running or not step then return end end
    local ok,value=pcall(step.poll or function() return true end,ctx)
    if not ok then result('fail',step.name,value); if step.fatal then finish() else step=nil end; return end
    if value=='abort' then finish(); return elseif value==true then step=nil; if self.index == #self.steps then finish() end; return end
    if step.timeout and ctx.elapsed()>=step.timeout then
      if not step.ask then result('fail',step.name,'timed out after '..step.timeout..' s') end
      if step.onTimeout then local good,err=pcall(step.onTimeout,ctx); if not good then result('fail',step.name,err) end end
      if step.fatal then finish() else step=nil; if self.index == #self.steps then finish() end end
    end
  end
  function r:answer(answer,note)
    if not self.running or not step or not step.ask or ctx.answer or not ({pass=true,fail=true,skip=true})[answer] then return end
    ctx.answer=answer; result(answer,step.name,note); status()
  end
  function r:stop() finish() end
  function r:status() status() end
  return r
end
return M
