package.path = 'probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local runner = require('arcadePlaytest/runner')
local lines, handlers, removed, statuses = {}, {}, {}, {}
local env = {
 line = function(s) lines[#lines+1] = s end,
 status = function(s) statuses[#statuses+1] = s end,
 listen = function(e, f) handlers[e] = f end,
 remove = function(e) removed[e] = true end,
 send = function() end, toast = function() end,
 decode = function(s) if s == 'json' then return {value=1} end end,
}
local r = runner.new(env)
local order = {}
local h = runner.helpers
r:start('suite', {
 h.action('first', function(c) order[#order+1]=1; c:pass('one'); c:listen('event', function(d) assert(d.value == 1) end) end),
 {name='second', timeout=1, poll=function(c) order[#order+1]=2; return true end},
 h.ask('question', 'Continue?', 2),
})
r:update(0); handlers.event('json'); r:update(0); r:update(0); r:answer('pass', 'yes'); r:update(0)
assert(order[1] == 1 and order[2] == 2 and removed.event)
assert(r.counts.pass == 2 and r.counts.fail == 0 and r.counts.skip == 0)
assert(lines[#lines]:find('PASS') and statuses[#statuses].question == nil)
for _, answer in ipairs({'fail','skip'}) do
 r:start('suite', {h.ask('q','?',1)}); r:update(0); r:answer(answer,'note'); r:update(0)
 assert(r.counts[answer] == 1)
end
r:start('suite', {h.ask('q','?',1)}); r:update(0); r:update(1); assert(r.counts.skip == 1)
local timed = false
r:start('suite', {{name='timeout', timeout=1, poll=function() end, onTimeout=function() timed=true end, fatal=true}, h.action('never',function() error('ran') end)})
r:update(0); r:update(1); assert(timed and r.counts.fail == 1 and not r.running)
r:start('suite', {{name='error',poll=function() error('broken') end}, {name='abort',poll=function() return 'abort' end}})
r:update(0); r:update(0); assert(r.counts.fail == 1 and not r.running)
r:start('suite', {h.action('listen',function(c) c:listen('stop',function() end) end), h.wait('wait', 2)}); r:update(0); r:stop(); assert(removed.stop)
print('runner tests passed')
for _, ending in ipairs({'finish','stop','abort','fatal'}) do
 local calls=0
 local steps={h.action('listen',function(c) c.listen('cleanup-event',function() end) end)}
 removed['cleanup-event']=nil
 if ending=='abort' then steps[2]={name='abort',poll=function() return 'abort' end}
 elseif ending=='fatal' then steps[2]={name='fatal',fatal=true,poll=function() error('fatal') end}
 elseif ending=='stop' then steps[2]=h.wait('wait',10) end
 steps.cleanup=function(c) calls=calls+1; assert(not removed['cleanup-event']); c.send('cleanup',{}) end
 r:start('cleanup',steps); r:update(0)
 if ending=='stop' then r:stop() elseif r.running then r:update(0) end
 r:stop(); assert(calls==1 and removed['cleanup-event'])
end
local steps={h.action('done',function() end)}
steps.cleanup=function() error('cleanup broke') end
r:start('cleanup',steps); r:update(0)
assert(r.counts.fail==1 and lines[#lines-1]:find('FAIL suite cleanup',1,true) and lines[#lines]:find('1 FAIL',1,true))
