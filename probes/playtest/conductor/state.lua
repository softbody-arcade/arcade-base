local files = require('files')
local json = require('json')
local sys = require('sys')
local M = {}

function M.new(dir, run)
  assert(type(run) == 'string' and run ~= '' and run ~= '.' and run ~= '..'
    and not run:find('[/%z]'), 'invalid run name')
  local ok, out = sys.run({'mkdir', '-p', '-m', '700', '--', dir})
  assert(ok, out)
  local path = dir .. '/' .. run .. '.state'
  local existing, err, code = io.open(path, 'rb')
  if existing then existing:close(); error(path .. ': run already exists') end
  assert(code == 2, err)

  local snapshot = {run = run, records = assert(json.decode('[]')), finished = false}
  local function save()
    files.writeAtomic(path, json.encode(snapshot))
  end
  save()
  local journal = {}
  function journal:record(kind, value)
    assert(not snapshot.finished, 'run already finished')
    assert(kind == 'unit' or kind == 'file' or kind == 'client', 'unexpected resource kind')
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
  return journal
end

function M.unfinished(dir)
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
    if not saved.finished then runs[#runs + 1] = run end
  end
  table.sort(runs)
  return runs
end

return M
