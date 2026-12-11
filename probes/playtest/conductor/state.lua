local files = require('files')
local json = require('json')
local sys = require('sys')
local M = {}

local kinds = {unit = true, file = true, client = true, run = true, created = true}

local function checkRun(run)
  assert(type(run) == 'string' and run ~= '' and run ~= '.' and run ~= '..'
    and not run:find('[/%z]'), 'invalid run name')
end

local function journalFor(path, snapshot)
  local function save()
    files.writeAtomic(path, json.encode(snapshot))
  end
  local journal = {}
  function journal:record(kind, value)
    assert(not snapshot.finished, 'run already finished')
    assert(kinds[kind], 'unexpected resource kind')
    assert(value ~= nil, 'expected a resource value')
    local index = #snapshot.records + 1
    snapshot.records[index] = {kind = kind, value = value}
    local written, reason = pcall(save)
    if not written then snapshot.records[index] = nil; error(reason) end
  end
  function journal:finish()
    snapshot.finished = true
    local written, reason = pcall(save)
    if not written then snapshot.finished = false; error(reason) end
  end
  function journal:records()
    local copy = {}
    for i, record in ipairs(snapshot.records) do copy[i] = record end
    return copy
  end
  function journal:isFinished() return snapshot.finished end
  return journal, save
end

function M.new(dir, run)
  checkRun(run)
  local ok, out = sys.run({'mkdir', '-p', '-m', '700', '--', dir})
  assert(ok, out)
  local path = dir .. '/' .. run .. '.state'
  local existing, err, code = io.open(path, 'rb')
  if existing then existing:close(); error(path .. ': run already exists') end
  assert(code == 2, err)

  local snapshot = {run = run, records = assert(json.decode('[]')), finished = false}
  local journal, save = journalFor(path, snapshot)
  save()
  return journal
end

function M.open(dir, run)
  checkRun(run)
  local path = dir .. '/' .. run .. '.state'
  local f, err, code = io.open(path, 'rb')
  if not f and code == 2 then return nil end
  local text, reason = assert(f, err):read('*a')
  assert(f:close())
  local snapshot = assert(json.decode(assert(text, reason)))
  assert(type(snapshot) == 'table' and snapshot.run == run and type(snapshot.finished) == 'boolean'
    and type(snapshot.records) == 'table', path .. ': invalid run state')
  return (journalFor(path, snapshot))
end

function M.unfinished(dir, pendingPublication)
  local directory, err, code = io.open(dir, 'rb')
  if not directory and code == 2 then return {} end
  assert(directory, err):close()
  local ok, names = sys.run({'find', dir, '-maxdepth', '1', '-type', 'f', '-name', '*.state', '-printf', '%f\\0'})
  assert(ok, names)
  local runs = {}
  for name in names:gmatch('[^%z]+') do
    local f = assert(io.open(dir .. '/' .. name, 'rb'))
    local text, reason = f:read('*a')
    assert(f:close())
    local saved = assert(json.decode(assert(text, reason)))
    local run = name:sub(1, -7)
    assert(saved.run == run and type(saved.finished) == 'boolean', name .. ': invalid run state')
    if not saved.finished then
      runs[#runs + 1] = run
    elseif pendingPublication then
      local info = {}
      for _, record in ipairs(saved.records) do
        if record.kind == 'run' then
          for key,value in pairs(record.value) do info[key] = value end
        end
      end
      if info.publication and pendingPublication(info,run) then runs[#runs + 1] = run end
    end
  end
  table.sort(runs)
  return runs
end

return M
