package.path = 'probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
local runner = require('arcadePlaytest/runner')
local multi = require('arcadePlaytest/multi')
local h = runner.helpers
local entries, states, store, signals = {}, {}, {}, {}
local mb = {}
function mb:append(entry)
  entries[#entries+1] = entry
  return #entries
end
function mb:requestState(id) return states[id] end
function mb:store() return store end
function mb:signaled(role, signal) return signals[role] == signal end

local lines, ctx
local noop = function() end
local r = runner.new({status=noop, toast=noop, now=function() return 0 end,
  line=function(_, record) lines[#lines+1] = record end})
local function start(role, step)
  if r.running then r:stop() end
  lines = {}
  r:start('suite', {step}, {context=function(c, api)
    ctx = c
    multi.context(mb, {run='run', launch='launch', role=role, own=role=='you'})(c, api)
  end})
  r:update(0)
end
local part = h.on('second', h.action('check', function(c) c.pass('check') end))
start('you', part)
assert(#lines == 1 and lines[1].kind == 'summary')
start('second', part)
assert(r.counts.pass == 1 and ctx.role == 'second' and ctx.isOwn == false)
assert(ctx.run == 'run' and ctx.launch == 'launch')
local opts = {resumeAt='next'}
local request = h.request('restart', 'rejoin', 'second', opts)
start('you', request)
assert(r.running and #entries == 1 and entries[1].kind == 'rejoin')
assert(entries[1].role == 'second' and entries[1].opts == opts)
states[1] = {state='done'}
r:update(0)
assert(r.counts.pass == 1)
start('you', request)
states[2] = {state='failed', error='refused'}
r:update(1)
assert(lines[1].kind == 'fail' and lines[1].detail == 'refused')
start('you', request)
r:update(239)
assert(r.running and #lines == 0)
r:update(1)
assert(lines[1].detail == 'timed out after 240 s')
start('you', h.waitFor('waiting', 'second', 'ready', 12))
ctx.signal('ready')
assert(entries[4].kind == 'signal' and entries[4].name == 'ready')
assert(not pcall(ctx.request, 'typo', 'you') and #entries == 4)
ctx.store.set('data', {n=false})
assert(entries[5].kind == 'store' and entries[5].key == 'data' and entries[5].value.n == false)
assert(ctx.store.get('data').n == false)
store.data = {n=false}
assert(ctx.store.get('data').n == false)
store.data = 'updated'
assert(ctx.store.get('data') == 'updated')
signals.second = 'ready'
r:update(1)
assert(r.counts.pass == 1)
start('second', h.ask('ask', 'Ready?'))
assert(lines[1].kind == 'fail' and lines[1].detail == 'no person at this client')
local missing = multi.missingRequired({required={second={'check 1','check 2'},you={'check 2'}}}, {
  {kind='fail', role='second', name='check 1'}, {kind='note', role='second', name='check 2'},
  {kind='pass', role='you', name='check 2'}})
assert(#missing == 1 and missing[1] == 'second: check 2')
print('multi_test passed')
