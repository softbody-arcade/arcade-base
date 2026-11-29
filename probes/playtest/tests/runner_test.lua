package.path = 'probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local runner = require('arcadePlaytest/runner')
local lines, handlers, removed, statuses = {}, {}, {}, {}
local sends, toasts = 0, 0
local env = {
 line = function(s) lines[#lines+1] = s end,
 status = function(s) statuses[#statuses+1] = s end,
 listen = function(e, f) handlers[e] = handlers[e] or {}; table.insert(handlers[e], f) end,
 remove = function(e) removed[e] = true end,
 send = function() sends=sends+1 end, toast = function() toasts=toasts+1 end,
 decode = function(s) if s == '{}'  then return {value=1} end end,
}
local r = runner.new(env)
local order = {}
local h = runner.helpers
r:start('suite', {
 h.action('first', function(c) order[#order+1]=1; c:pass('one'); c:listen('event', function(d) assert(d.value == 1) end) end),
 {name='second', timeout=1, poll=function(c) order[#order+1]=2; return true end},
 h.ask('question', 'Continue?', 2),
})
r:update(0); handlers.event[1]('{}'); r:update(0); r:update(0); r:answer('pass', 'yes'); r:update(0)
assert(order[1] == 1 and order[2] == 2 and removed.event)
assert(r.counts.pass == 2 and r.counts.fail == 0 and r.counts.skip == 0)
assert(lines[#lines]:find('PASS') and statuses[#statuses].question == nil)
for _, answer in ipairs({'fail','skip'}) do
 r:start('suite', {h.ask('q','?',1)}); r:update(0); r:answer(answer,'note'); r:update(0)
 assert(r.counts[answer] == 1)
end
local beforeAsk=#lines
r:start('suite', {h.ask('q','?',1)}); r:update(0); r:update(1); assert(r.counts.skip == 1 and r.counts.fail==0)
for i=beforeAsk+1,#lines do assert(not lines[i]:match('^FAIL')) end
local timed = false
r:start('suite', {{name='timeout', timeout=1, poll=function() end, onTimeout=function() timed=true end, fatal=true}, h.action('never',function() error('ran') end)})
r:update(0); r:update(1); assert(timed and r.counts.fail == 1 and not r.running)
r:start('suite', {{name='error',poll=function() error('broken') end}, {name='abort',poll=function() return 'abort' end}})
r:update(0); r:update(0); assert(r.counts.fail == 1 and not r.running)
r:start('suite', {h.action('listen',function(c) c:listen('stop',function() end) end), h.wait('wait', 2)}); r:update(0); r:stop(); assert(removed.stop)
for _, ending in ipairs({'finish','stop','abort','fatal'}) do
 local calls=0
 local listenerPresent=false
 local sendsBefore=sends
 local steps={h.action('listen',function(c) c.listen('cleanup-event',function() end) end)}
 removed['cleanup-event']=nil
 if ending=='abort' then steps[2]={name='abort',poll=function() return 'abort' end}
 elseif ending=='fatal' then steps[2]={name='fatal',fatal=true,poll=function() error('fatal') end}
 elseif ending=='stop' then steps[2]=h.wait('wait',10) end
 steps.cleanup=function(c) calls=calls+1; listenerPresent=not removed['cleanup-event']; c.send('cleanup',{}) end
 r:start('cleanup',steps); r:update(0)
 if ending=='stop' then r:stop() elseif r.running then r:update(0) end
 r:stop(); assert(calls==1 and listenerPresent and removed['cleanup-event'] and sends==sendsBefore+1)
end
local steps={h.action('done',function() end)}
steps.cleanup=function() error('cleanup broke') end
r:start('cleanup',steps); r:update(0)
assert(r.counts.fail==1 and lines[#lines-1]:find('FAIL suite cleanup',1,true) and lines[#lines]:find('1 FAIL',1,true))
local callbacks, saved, captured = 0
r:start('listeners', {h.action('listen',function(c)
 captured=c; c.listen('same',function() callbacks=callbacks+1 end); c.listen('same',function() callbacks=callbacks+1 end)
 end),h.wait('wait',5)})
r:update(0); saved=handlers.same[1]; assert(#handlers.same==1); saved('{}'); assert(#captured.events('same')==1 and callbacks==2)
r:stop(); local n=#lines; saved('{}'); captured.pass('late'); assert(#lines==n and callbacks==2)
local nextCtx
r:start('next',{h.action('capture',function(c) nextCtx=c end),h.wait('waiting',1)}); r:update(0); saved('{}'); local beforeSends,beforeToasts=sends,toasts; captured.send('late'); captured.toast('late'); assert(callbacks==2 and #nextCtx.events('same')==0 and sends==beforeSends and toasts==beforeToasts); r:stop()
local after=false
r:start('abort',{{name='abort',poll=function() return 'abort' end},h.action('never',function() after=true end)}); r:update(0); r:update(0); assert(not after)
for _, callback in ipairs({'enter','poll'}) do
 local s={name=callback,timeout=2}; s[callback]=function() r:stop() end
 r:start('stop', {s}); assert(pcall(function() r:update(0) end) and not r.running)
end
r:start('bad',{true,h.action('after',function() after=true end)}); r:update(0); r:update(0); assert(r.counts.fail==1 and after)
local elapsed
local early={h.wait('wait',1)}; early.cleanup=function(c) elapsed=c.elapsed() end
r:start('early',early); r:stop(); assert(elapsed==0)
r:start('empty',{}); r:update(0); assert(statuses[#statuses].index==0)
r:start('timeouts',{{name='slow',timeout=1,poll=function() end},h.action('after',function() after=true end)})
after=false; r:update(0); r:update(1); assert(lines[#lines]=='FAIL slow: timed out after 1 s'); r:update(0); assert(after)
beforeAsk=#lines
r:start('ask',{h.ask('ask','Really?',1)}); r:update(0); assert(statuses[#statuses].question=='Really?'); r:update(1); assert(lines[#lines-1]=='SKIP ask: no answer' and r.counts.skip==1 and r.counts.fail==0); for i=beforeAsk+1,#lines do assert(not lines[i]:match('^FAIL')) end
local decodeCalls=0
local oldDecode=env.decode
env.decode=function(s) decodeCalls=decodeCalls+1; return oldDecode(s) end
local received={}
r:start('decode',{h.action('listen',function(c) c.listen('raw',function(d) received[#received+1]=d end) end),h.wait('wait',1)})
r:update(0); handlers.raw[1]('plain'); handlers.raw[1](' {}'); assert(decodeCalls==1 and received[1]=='plain'); r:stop()
r:start('stringtimeout',{{name='slow',timeout='1',poll=function() end},h.action('after',function() after=true end)})
after=false; r:update(0); r:update(1); assert(lines[#lines]=='FAIL slow: timed out after 1 s'); r:update(0); assert(after)
local polled=false
r:start('badtimeout',{{name='bad',timeout='five',poll=function() polled=true end},h.action('after',function() after=true end)})
after=false; r:update(0); assert(lines[#lines]=='FAIL bad: invalid timeout: five' and not polled); r:update(0); assert(after)
r:start('badfatal',{{name='bad',timeout='five',fatal=true,poll=function() end},h.action('after',function() after=true end)})
after=false; r:update(0); assert(not r.running and not after)
for _,bad in ipairs({'nan','1e999','-1e999',0/0,math.huge}) do
 r:start('nonfinite',{h.ask('q','?',bad)}); r:update(0)
 assert(not r.running and r.counts.fail==1 and r.counts.skip==0)
end
local extendSteps
extendSteps={{name='extend',timeout=1,poll=function(c) if c.elapsed()>=1 then extendSteps[1].timeout=2 end end}}
r:start('extend',extendSteps); r:update(0); r:update(1); assert(r.running and r.counts.fail==0)
r:update(1); assert(r.counts.fail==1 and lines[#lines-1]=='FAIL extend: timed out after 2 s')
local breakSteps
breakSteps={{name='break',timeout=1,poll=function() breakSteps[1].timeout='nan' end}}
r:start('break',breakSteps); r:update(0); assert(r.counts.fail==1 and lines[#lines-1]=='FAIL break: invalid timeout: nan')
local inner=false
local outer={h.action('one',function(c) c.pass('one') end)}
outer.cleanup=function() r:start('inner',{h.action('inner',function() inner=true end)}) end
r:start('outer',outer); r:update(0); r:update(0)
assert(not r.running and r.suite=='outer' and lines[#lines]=='Summary: 1 PASS, 0 FAIL, 0 SKIP'); r:update(0); assert(not inner)
local live, old
r:start('clarity', {{name='waiting', description='Waiting for weather', timeout=10, enter=function(c) live=c end, poll=function() end}, h.ask('question','?',10), h.ask('next','?',10)})
r:update(0); assert(statuses[#statuses].description=='Waiting for weather' and statuses[#statuses].timeout==10 and statuses[#statuses].remaining==10)
r:update(3); r:status(); assert(statuses[#statuses].remaining==7)
live.say('round ended'); assert(statuses[#statuses].say=='round ended' and lines[#lines]=='NOTE round ended')
live:fail('check','broken'); assert(statuses[#statuses].reason=='broken')
live.say('after fail'); assert(statuses[#statuses].reasonLine=='FAIL check: broken')
live:skip('check','missing'); assert(statuses[#statuses].reason=='missing' and statuses[#statuses].reasonLine=='SKIP check: missing')
live.say('next thing'); assert(statuses[#statuses].reason=='missing' and statuses[#statuses].reasonLine=='SKIP check: missing')
live:pass('check'); assert(statuses[#statuses].reason==nil and statuses[#statuses].reasonLine==nil)
old=live; r:stop()
r:start('questions',{h.ask('first','?',10),h.ask('second','?',10),h.ask('third','?',10)})
r:update(0); assert(statuses[#statuses].say==nil); r:answer('pass','',2); assert(r.counts.pass==0); r:answer('pass','',1); assert(r.counts.pass==1); r:update(0); r:update(0); r:answer('pass',''); assert(r.counts.pass==2); r:update(0); r:update(0); r:answer('skip','',3); assert(r.counts.skip==1)
local current
r:start('events',{h.action('capture',function(c) current=c end),h.wait('wait',10)}); r:update(0)
old.events('isolated')[1]='old'; assert(#current.events('isolated')==0)
r:stop(); local sb,tb=sends,toasts; current.send('late'); current.toast('late'); assert(sends==sb and toasts==tb)
local firstCtx, later=false, false
r:start('guards',{h.action('listen',function(c) firstCtx=c; c.listen('guard',function() r:stop() end); c.listen('guard',function() later=true end) end),h.wait('wait',10)})
r:update(0); local guard=handlers.guard[#handlers.guard]; guard('{}'); assert(not later); guard('{}'); assert(#firstCtx.events('guard')==1)
local prior, replacement
local decodeBefore=env.decode
env.decode=function() r:start('replacement',{h.action('capture',function(c) replacement=c end),h.wait('wait',10)}); r:update(0); return {} end
r:start('decode-restart',{h.action('listen',function(c) prior=c; c.listen('restart',function() error('stale callback') end) end),h.wait('wait',10)})
r:update(0); handlers.restart[#handlers.restart]('{}'); assert(#prior.events('restart')==1 and #replacement.events('restart')==0 and r.counts.fail==0); env.decode=decodeBefore; r:stop()
local sayCtx
r:start('say-clear',{{name='one',enter=function(c) sayCtx=c; c:say('working') end,poll=function() return true end},h.wait('two',10)})
r:update(0); assert(statuses[#statuses].say=='working'); r:update(0); assert(statuses[#statuses].step=='two' and statuses[#statuses].say==nil); r:stop()
local staleCtx
r:start('stale-listen',{h.action('grab',function(c) staleCtx=c end),h.wait('wait',10)}); r:update(0); r:stop()
handlers.late=nil; staleCtx.listen('late',function() end); assert(handlers.late==nil)
local fresh, freshCalls = nil, 0
r:start('fresh-listen',{h.action('grab',function(c) fresh=c end),h.wait('wait',10)}); r:update(0)
handlers.shared=nil; staleCtx.listen('shared',function() error('stale') end); fresh.listen('shared',function() freshCalls=freshCalls+1 end)
assert(handlers.shared and #handlers.shared==1); handlers.shared[1]('x'); assert(freshCalls==1 and #fresh.events('shared')==1 and r.counts.fail==0); r:stop()
local sayer
r:start('say-once',{{name='wait',enter=function(c) sayer=c end,poll=function(c) c.say('waiting') end},h.wait('after',1)})
local linesBefore, statusesBefore = #lines, #statuses
r:update(0); r:update(0); r:update(0)
local notes=0; for i=linesBefore+1,#lines do if lines[i]=='NOTE waiting' then notes=notes+1 end end
assert(notes==1 and #statuses-statusesBefore<=2)
sayer.say('changed'); assert(lines[#lines]=='NOTE changed' and statuses[#statuses].say=='changed')
local beforeNil, statusesNil = #lines, #statuses; sayer.say(nil); assert(#lines==beforeNil and #statuses==statusesNil and statuses[#statuses].say=='changed'); r:stop()
local resetCtx
r:start('reset',{h.action('grab',function(c) resetCtx=c; c.say('hello'); c.fail('x','bad') end),h.wait('wait',10)}); r:update(0)
r:start('reset2',{h.wait('wait',10)}); assert(statuses[#statuses].suite=='reset2' and statuses[#statuses].say==nil and statuses[#statuses].reason==nil and statuses[#statuses].reasonLine==nil); r:stop()
local passCtx
r:start('passdetail',{h.action('grab',function(c) passCtx=c; c.fail('x','bad'); c.pass('y','fine') end)}); r:update(0); assert(r.reason==nil and r.reasonLine==nil)
r:start('progress-wait',{{name='wait',enter=function(c) c.pass('partial') end,poll=function() end}}); r:update(0); assert(not r:progress().firstDone); r:stop()
local records={}
env.now=function() return 123.5 end
local oldLine=env.line
env.line=function(s,record) oldLine(s); records[#records+1]=record end
local called=0
r:start('conducted',{h.action('first',function() end)}, {context=function(c,api) called=called+1; api.result('look','sky',nil,{shot='a.png'}) end})
assert(called==1 and records[#records].at==123.5 and records[#records].shot=='a.png')
assert(not r:progress().firstDone); r:update(0); assert(r.outcome=='completed' and r:progress().firstDone and not r:progress().running)
r:start('stop',{h.wait('wait',5)}); r:stop('lease'); assert(r.outcome=='stopped' and r.stopReason=='lease')
r:start('stop',{h.wait('wait',5)}); r:stop(); assert(r.outcome=='stopped' and r.stopReason=='stop')
local badCleanup={h.action('x',function() end)}; badCleanup.cleanup=function() error('bad') end
r:start('cleanup',badCleanup); r:update(0); assert(r.outcome=='stopped')
local entered=false
r:start('resume',{h.action('skip',function() error('entered') end),h.action('resume',function() entered=true end)}, {from='resume'}); r:update(0); assert(entered and r.outcome=='completed')
r:start('resume',{h.action('x',function() end)}, {from='missing'}); assert(r.outcome=='stopped' and lines[#lines-1]=='FAIL resume: no step missing')
r:start('defaults',{{name='plain',poll=function() end},h.ask('ask','?')},{defaults={step=120,ask=300}}); r:update(0); assert(statuses[#statuses].timeout==120); r:update(120); r:update(0); assert(statuses[#statuses].timeout==300 and r:progress().index==2 and r:progress().firstDone); r:stop()
env.line=oldLine
r:start('fatal-reason',{{name='f',fatal=true,enter=function() error('x') end}}); r:update(0); assert(r.outcome=='stopped' and r.stopReason=='fatal')
print('runner tests passed')
