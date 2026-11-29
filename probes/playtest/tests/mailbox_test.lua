package.path = 'probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local files, reads, t = {}, 0, 1000
local function encode(v)
  if type(v) == 'table' then
    local parts = {}
    for k, x in pairs(v) do parts[#parts + 1] = '[' .. encode(k) .. ']=' .. encode(x) .. ',' end
    return '{' .. table.concat(parts) .. '}'
  end
  if type(v) == 'string' then return string.format('%q', v) end
  return tostring(v)
end
local fs = {read = function(p) reads = reads + 1; return files[p] end, write = function(p, s) files[p] = s end, now = function() return t end, encode = encode, decode = function(s) return assert(loadstring('return ' .. s))() end}
local mb = require('arcadePlaytest/mailbox').new(fs, {run='r1', launch='L1'})
local path = 'settings/arcade-playtest/'
mb:poll()
assert(not mb:leaseOk() and not mb:goFor(1) and not mb:joinNow(), 'missing mailbox')
local box = {run='r1', launch='L1', heartbeat=1000, go={attempt=1, ['until']=1015}, joinNow=true, startNow=false, leaveNow=false, over=false, signals={second={seated=true}}, store={k=1}, requests={['L1-1']={state='done'}}}
files[path .. 'mailbox.json'] = encode(box); t=1009; mb:poll()
assert(mb:leaseOk() and mb:goFor(1) and not mb:goFor(2), 'live lease and go')
assert(mb:joinNow() and not mb:startNow() and not mb:leaveNow() and not mb:over(), 'flags')
assert(mb:signaled('second','seated') and not mb:signaled('second','other') and not mb:signaled('first','seated'), 'signals')
assert(mb:store().k == 1 and mb:requestState('L1-1').state == 'done' and mb:requestState('nope') == nil, 'store and requests')
t=1010; assert(not mb:leaseOk() and not mb:goFor(1), 'expired lease')
box.heartbeat=1020; files[path .. 'mailbox.json']=encode(box); t=1021; mb:poll(); assert(mb:leaseOk() and not mb:goFor(1), 'expired go')
box.run='r2'; files[path .. 'mailbox.json']=encode(box); t=1022; mb:poll(); assert(not mb:leaseOk(), 'other run')
box.run='r1'; box.launch='L0'; files[path .. 'mailbox.json']=encode(box); t=1023; mb:poll(); assert(not mb:leaseOk(), 'other launch')
t=1024; local before=reads; mb:poll(); mb:poll(); assert(reads == before+1, 'poll rate'); t=t+0.5; mb:poll(); assert(reads == before+2, 'poll interval')
t=2000; local id1=mb:append({kind='signal',name='seated'}); local id2=mb:append({kind='store',key='k',value=2})
assert(id1=='L1-1' and id2=='L1-2', 'request ids')
local lines={}; for line in files[path .. 'requests.jsonl']:gmatch('([^\n]*)\n') do lines[#lines+1]=fs.decode(line) end
assert(#lines==2 and files[path .. 'requests.jsonl']:sub(-1)=='\n', 'request lines')
for i, v in ipairs(lines) do assert(v.run=='r1' and v.launch=='L1' and v.id=='L1-'..i and v.at==2000, 'request identity') end
assert(lines[1].kind=='signal' and lines[1].name=='seated' and lines[2].kind=='store' and lines[2].key=='k' and lines[2].value==2, 'request fields')
mb:writeStatus({phase='joined'}); local s=fs.decode(files[path .. 'status.json']); assert(s.phase=='joined' and s.run=='r1' and s.launch=='L1' and s.at==t, 'status')
mb:writeOutcome({outcome='completed',invocation='i1'}); s=fs.decode(files[path .. 'outcome.json']); assert(s.outcome=='completed' and s.invocation=='i1' and s.run=='r1' and s.launch=='L1', 'outcome')
mb:writeMeta({required={},timeoutSum=5}); s=fs.decode(files[path .. 'meta.json']); assert(type(s.required)=='table' and s.timeoutSum==5 and s.run=='r1' and s.launch=='L1', 'meta')
files[path .. 'mailbox.json']='invalid'; t=2001; mb:poll(); assert(not mb:leaseOk(), 'invalid mailbox')
local missing = require('arcadePlaytest/mailbox').new(fs, {})
files[path .. 'mailbox.json']=encode({heartbeat=t, joinNow=true, go={['until']=t+10}})
missing:poll(); assert(not missing:leaseOk() and not missing:joinNow() and not missing:goFor(nil), 'missing identity refused')
box.run='r1'; box.launch='L1'; box.heartbeat=t; box.go={['until']=t+10}
files[path .. 'mailbox.json']=encode(box); t=t+1; mb:poll(); assert(not mb:goFor(nil), 'missing attempt refused')
box.go.attempt=1; files[path .. 'mailbox.json']=encode(box); t=t+1; mb:poll(); assert(not mb:goFor('1'), 'string attempt refused')
box.heartbeat=t+100; files[path .. 'mailbox.json']=encode(box); t=t+1; mb:poll(); assert(not mb:leaseOk() and not mb:goFor(1), 'future heartbeat refused')
box.heartbeat=t+2; files[path .. 'mailbox.json']=encode(box); t=t+1; mb:poll(); assert(mb:leaseOk(), 'small clock skew accepted')
local second = require('arcadePlaytest/mailbox').new(fs, {run='r1', launch='L1'})
assert(second:append({kind='signal'})=='L1-3', 'counter resumes from existing requests')
local unreadable = {}
local guarded = require('arcadePlaytest/mailbox').new({read=function(p)
  if unreadable[p] then return nil end
  return files[p]
end, write=function(p, s) files[p]=s end, now=fs.now, encode=encode, decode=fs.decode,
  exists=function(p) return files[p] ~= nil or unreadable[p] == true end}, {run='r1', launch='L9'})
files[path .. 'requests.jsonl']=nil
assert(guarded:append({kind='signal',name='a'})=='L9-1', 'a missing requests file starts a new one')
local kept=files[path .. 'requests.jsonl']
unreadable[path .. 'requests.jsonl']=true
assert(not pcall(guarded.append, guarded, {kind='signal',name='b'}), 'an unreadable requests file fails the append')
assert(files[path .. 'requests.jsonl']==kept, 'the unreadable file is never overwritten with one line')
unreadable[path .. 'requests.jsonl']=nil
assert(guarded:append({kind='signal',name='c'})=='L9-2' and select(2, files[path .. 'requests.jsonl']:gsub('\n','\n'))==2)
print('mailbox tests passed')
