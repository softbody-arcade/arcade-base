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
  r:start('suite', step.name and {step} or step, {context=function(c, api)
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
assert(ctx.store.get('data').n == false, 'a pending write stays pending until its own request is acknowledged')
states[5] = {state='done'}
assert(ctx.store.get('data') == 'updated')
start('you', h.waitFor('race', 'second', 'never', 12))
ctx.store.set('turn', 'A')
local first = #entries
store.turn = 'B'
assert(ctx.store.get('turn') == 'A', 'the mailbox shows another writer while the own write is unacknowledged')
store.turn = 'A'
states[first] = nil
assert(ctx.store.get('turn') == 'A')
store.turn = 'B'
assert(ctx.store.get('turn') == 'A', 'A, B, A: the stale equal value does not release the pending write')
states[first] = {state='done'}
assert(ctx.store.get('turn') == 'B', 'once acknowledged the mailbox value wins')
start('you', h.waitFor('waiting', 'second', 'ready', 12))
signals.second = 'ready'
r:update(1)
assert(r.counts.pass == 1)
start('second', h.ask('ask', 'Ready?'))
assert(lines[1].kind == 'fail' and lines[1].detail == 'no person at this client')
local missing = multi.missingRequired({required={second={'check 1','check 2'},you={'check 2'}}}, {
  {kind='fail', role='second', name='check 1'}, {kind='note', role='second', name='check 2'},
  {kind='pass', role='you', name='check 2'}})
assert(#missing == 1 and missing[1] == 'second: check 2')
local calls, blocked = 0, false
local actions = {switch_next_vehicle={ctx='tlua',
  onDown='extensions.core_input_vehicleSwitching.switchCycleVehicle(PLAYER, 1)'}}
extensions = {core_input_vehicleSwitching={switchCycleVehicle=function(player, direction)
  assert(player == 0 and direction == 1)
  calls = calls + 1
end}}
be = {getPlayerVehicleID=function(_, player) assert(player == 0) return 42 end}
core_input_actionFilter = {isActionBlocked=function(action) return blocked and action == 'switch_next_vehicle' end}
core_input_actions = {getActiveActions=function() return actions end,
  executeCommand=function(evt, value, vehicle, player)
    assert(evt == actions.switch_next_vehicle and value == 1 and vehicle == 42 and player == 0)
    assert(loadstring((evt.onDown:gsub('PLAYER', tostring(player)))))()
    return 1
  end}
local cycle = h.input('cycle', 'switch_next_vehicle')
start('you', cycle)
assert(calls == 1 and lines[1].kind == 'pass')
blocked = true
start('you', cycle)
assert(calls == 1 and lines[1].kind == 'fail' and lines[1].detail == 'blocked: switch_next_vehicle')
start('you', h.input('unknown', 'absent'))
assert(calls == 1 and lines[1].kind == 'fail' and lines[1].detail:find('absent'))

local files, completed = {}, {}
package.loaded.screenshot = {createScreenshotTracked=function(params)
  assert(params.writeJPG == false)
  files[#files+1] = params.filename .. '.png'
  return #files
end, getScreenshotCompletion=function(id)
  assert(files[id])
  return completed[id]
end}
local look = h.look('sky / check', '?')
start('you', {look, look})
r:update(1)
assert(#files == 1 and files[1] == 'screenshots/arcade-playtest/run/launch-1.png' and #lines == 0)
completed[1] = {id=1, result=0, filename=files[1], phase='done'}
r:update(1)
r:update(0)
assert(#lines == 1 and lines[1].kind == 'look' and lines[1].name == 'sky / check')
assert(lines[1].detail == '?' and lines[1].shot == files[1])
assert(#files == 2 and files[2] == 'screenshots/arcade-playtest/run/launch-2.png')
completed[2] = {id=2, result=1, filename=files[2], phase='error'}
r:update(0)
assert(lines[2].kind == 'fail' and lines[2].name == 'sky / check')
start('you', look)
r:update(14)
assert(#lines == 0)
r:update(1)
assert(lines[1].kind == 'fail' and lines[1].detail == 'timed out after 15 s')
print('multi_test passed')
