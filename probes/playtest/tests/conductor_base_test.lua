package.path = 'probes/playtest/conductor/?.lua;' .. package.path
local ffi = require('ffi')
local json = require('json')
local sys = require('sys')
local files = require('files')
local state = require('state')

ffi.cdef[[
char *mkdtemp(char *template);
int kill(int pid, int signal);
int getpid(void);
int prctl(int option, ...);
]]

local template = ffi.new('char[64]', '/tmp/arcade-conductor-test-XXXXXX')
assert(ffi.C.mkdtemp(template) ~= nil)
local tmp = ffi.string(template)

local function read(path)
  local f = assert(io.open(path, 'rb'))
  local contents = assert(f:read('*a'))
  assert(f:close())
  return contents
end

local function write(path, text, mode)
  local f = assert(io.open(path, mode or 'wb'))
  assert(f:write(text))
  assert(f:close())
end

local function command(...)
  local ok, out = sys.run({...})
  assert(ok, out)
end

local function testJson()
  local escaped = '"\\\t\r\n\b\f\0'
  local value = assert(json.decode(json.encode({text = escaped, list = {json.null, false, 0.125}})))
  assert(value.text == escaped and value.list[1] == json.null and value.list[2] == false and value.list[3] == 0.125)
  assert(json.decode([["\u0061\u20ac\ud83d\ude80"]]) == 'a€🚀')
  assert(json.encode(assert(json.decode('[]'))) == '[]')
  assert(json.encode(assert(json.decode('{}'))) == '{}')
  for _, invalid in ipairs({'01', '1e', '1.', '[1,]', '{}x', '"\n"', [["\ud800"]], '{"a":}'}) do
    local v, err = json.decode(invalid)
    assert(v == nil and err, invalid)
  end
end

local function testProcesses()
  local ok, out, code = sys.run({'sh', '-c', 'echo out; exit 3'})
  assert(ok == false and out == 'out\n' and code == 3)
  ok, out, code = sys.run({'printf', '%s', "a b'$(x)"})
  assert(ok and out == "a b'$(x)" and code == 0)
  ok, out = sys.run({'sh', '-c', 'echo err >&2'})
  assert(ok and out == 'err\n')
  local pid = sys.spawn({'sleep', '5'}, tmp .. '/child.log')
  assert(sys.wait(pid, false) == false)
  assert(ffi.C.kill(pid, 9) == 0)
  local done, status = sys.wait(pid, true)
  assert(done and status == 137)

  local PR_SET_CHILD_SUBREAPER = 36
  assert(ffi.C.prctl(PR_SET_CHILD_SUBREAPER, ffi.new('unsigned long', 1)) == 0)
  local function checkGrandchild(script)
    local ok, output, code = sys.run({'sh', '-c', script}, 0.5)
    local child = assert(tonumber(output))
    local deadline = sys.mono() + 1
    while ffi.C.waitpid(child, nil, 1) == 0 do
      if sys.mono() >= deadline then
        assert(ffi.C.kill(child, 9) == 0)
        sys.wait(child, true)
        error('grandchild survived command timeout')
      end
      sys.sleep(0.02)
    end
    assert(not ok and code == 'timeout')
    assert(ffi.C.kill(child, 0) == -1 and ffi.errno() == 3)
  end
  checkGrandchild('sleep 30 & echo $!; wait')
  checkGrandchild([[(trap '' TERM; exec sleep 30) & echo $!; wait]])
  assert(ffi.C.prctl(PR_SET_CHILD_SUBREAPER, ffi.new('unsigned long', 0)) == 0)
  ok, out = sys.run({'readlink', '/proc/self/fd/0'})
  assert(ok and out == '/dev/null\n', 'child stdin is /dev/null')

  local started = sys.mono()
  ok, out, code = sys.run({'sh', '-c', 'echo $$; exec sleep 30'}, 1)
  assert(ok == false and code == 'timeout' and sys.mono() - started >= 1)
  assert(ffi.C.kill(assert(tonumber(out)), 0) == -1 and ffi.errno() == 3)
  started = sys.mono()
  ok, out, code = sys.run({'sh', '-c', [[trap '' TERM; echo $$; exec sleep 30]]}, 0.2)
  assert(ok == false and code == 'timeout' and ffi.C.kill(assert(tonumber(out)), 0) == -1 and ffi.errno() == 3)
  assert(sys.mono() - started >= 5.2, 'allows five seconds after TERM')
  started = sys.mono()
  ok, out, code = sys.run({'sleep', '30'}, 0.3)
  assert(ok == false and code == 'timeout' and sys.mono() - started < 2, 'a command that exits on TERM is not kept for five seconds')
  assert(math.abs(sys.now() - os.time()) <= 1)
  assert(sys.systemdQuote('a$b%c d') == '"a$$b%c d"', 'keeps literal percent')
  assert(sys.systemdQuote('a$b c') == '"a$$b c"')
  assert(sys.systemdQuote('x%"\\\n') == [["x%\"\\\n"]])
end

local function testState()
  local dir = tmp .. '/journal'
  assert(#state.unfinished(dir) == 0)
  local a = state.new(dir, 'one')
  local b = state.new(dir, 'two')
  local path = tmp .. '/future-file'
  a:record('unit', 'playtest.service')
  a:record('file', path)
  a:record('client', 'slot1')
  local saved = assert(json.decode(read(dir .. '/one.state')))
  assert(saved.run == 'one' and saved.records[2].kind == 'file' and saved.records[2].value == path)
  assert(saved.records[1].value == 'playtest.service' and saved.records[3].value == 'slot1')
  assert(not io.open(path))
  assert(not pcall(state.new, dir, 'one'))
  b:finish()
  local pending = state.unfinished(dir)
  assert(#pending == 1 and pending[1] == 'one')
  a:finish()
  assert(#state.unfinished(dir) == 0)

  local c = state.new(dir, 'three')
  c:record('run', {mode = 'suite', report = tmp .. '/report', suite = 'demo'})
  c:record('unit', 'extra.service')
  assert(state.open(dir, 'missing') == nil)
  assert(not pcall(state.open, dir, '../one'))
  local reopened = assert(state.open(dir, 'three'))
  local saved = reopened:records()
  assert(#saved == 2 and saved[1].kind == 'run' and saved[1].value.suite == 'demo' and saved[2].value == 'extra.service')
  saved[1] = nil
  assert(#reopened:records() == 2, 'records() returns a copy')
  assert(not reopened:isFinished())
  reopened:record('file', path)
  assert(#assert(state.open(dir, 'three')):records() == 3)
  assert(#state.unfinished(dir) == 1)
  reopened:finish()
  assert(assert(state.open(dir, 'three')):isFinished())
  assert(#state.unfinished(dir) == 0)
  assert(not pcall(reopened.record, reopened, 'file', path), 'a finished journal refuses records')
  write(dir .. '/broken.state', '{"run":"other","records":[],"finished":false}')
  assert(not pcall(state.open, dir, 'broken'))
  assert(os.remove(dir .. '/broken.state'))
end

local function testOwn()
  local root = tmp .. '/own'
  local protocol = root .. '/settings/arcade-playtest'
  local outside = tmp .. '/outside'
  command('mkdir', '-p', root .. '/settings', outside)
  write(outside .. '/keep', 'untouched')
  local function refused()
    assert(not pcall(files.prepareOwn, root, 'run', 'suite'))
    assert(read(outside .. '/keep') == 'untouched')
  end
  command('ln', '-s', outside, protocol)
  refused()
  assert(os.remove(protocol))
  command('mkdir', '-p', protocol)
  write(protocol .. '/join.json', 'old')
  command('ln', outside .. '/keep', protocol .. '/mailbox.json')
  refused()
  assert(read(protocol .. '/join.json') == 'old')
  assert(os.remove(protocol .. '/mailbox.json'))
  command('ln', '-s', outside .. '/keep', protocol .. '/status.json')
  refused()
  assert(os.remove(protocol .. '/status.json'))
  assert(not pcall(files.prepareOwn, root, '../escape', 'suite'))
  assert(not pcall(files.prepareOwn, root, 'run', '../escape'))
  files.prepareOwn(root, 'run', 'suite')
  local names = {'join.json','mailbox.json','status.json','meta.json','requests.jsonl','outcome.json','suite.lines.jsonl','suite.txt'}
  for _, name in ipairs(names) do
    assert(read(protocol .. '/' .. name) == '')
    write(protocol .. '/' .. name, 'old launch')
  end
  files.prepareOwn(root, 'run', 'suite')
  for _, name in ipairs(names) do assert(read(protocol .. '/' .. name) == '') end
end

local function testCapture()
  local root = tmp .. '/capture-client'
  local outside = tmp .. '/capture-outside'
  local capture = root .. '/screenshots/arcade-playtest/run'
  command('mkdir', '-p', root, outside)
  write(outside .. '/keep', 'untouched')
  for _, link in ipairs({root .. '/screenshots', root .. '/screenshots/arcade-playtest', capture}) do
    if link ~= root .. '/screenshots' then command('mkdir', '-p', link:match('^(.*)/[^/]*$')) end
    command('ln', '-s', outside, link)
    assert(not pcall(files.captureFolder, root, 'run'), link)
    assert(not pcall(files.captureFolder, root, 'run', 'x'), link)
    assert(read(outside .. '/keep') == 'untouched')
    assert(os.remove(link))
  end
  command('rm', '-rf', '--', root .. '/screenshots')
  local id = files.captureFolder(root, 'run')
  assert(type(id) == 'string' and id:match('^%d+:%d+:%d+$'), tostring(id))
  assert(not pcall(files.captureFolder, root, 'run'), 'a first launch refuses an existing run folder')
  assert(files.captureFolder(root, 'run', id) == id, 'a later launch accepts the same directory')
  assert(files.captureId(root, 'run') == id)
  assert(not pcall(files.captureFolder, root, 'run', '1:2:3'), 'another identity is refused')
  assert(not pcall(files.captureFolder, root, '../run'))
  write(capture .. '/shot.png', 'image')
  assert(files.removeCapture(root, 'run', id) == false, 'a folder with files stays')
  assert(read(capture .. '/shot.png') == 'image')
  assert(not pcall(files.removeCapture, root, 'run', '1:2:3'))
  assert(os.remove(capture .. '/shot.png'))
  command('mv', capture, capture .. '.moved')
  command('mkdir', capture)
  assert(not pcall(files.captureFolder, root, 'run', id), 'a swapped folder is refused')
  assert(not files.captureId(root, 'gone'))
  command('rmdir', capture)
  command('mv', capture .. '.moved', capture)
  assert(files.captureFolder(root, 'run', id) == id)
  assert(files.removeCapture(root, 'run', id) == true, 'an empty folder is removed')
  assert(not io.open(capture))
  assert(files.removeCapture(root, 'run', id) == true, 'removing twice is harmless')
end

local function testExclusive()
  local dir = tmp .. '/exclusive'
  local outside = tmp .. '/exclusive-outside'
  command('mkdir', '-p', dir, outside)
  write(outside .. '/keep', 'untouched')
  files.createNew(dir .. '/new.txt', 'text')
  assert(read(dir .. '/new.txt') == 'text')
  assert(not pcall(files.createNew, dir .. '/new.txt', 'again'))
  assert(read(dir .. '/new.txt') == 'text', 'an existing file is refused')
  command('ln', '-s', outside .. '/keep', dir .. '/link.txt')
  assert(not pcall(files.createNew, dir .. '/link.txt', 'bad'))
  assert(not pcall(sys.spawn, {'echo', 'bad'}, dir .. '/link.txt'))
  assert(read(outside .. '/keep') == 'untouched', 'nothing is written through a link')
  command('ln', '-s', outside, dir .. '/linkdir')
  assert(not pcall(files.createNew, dir .. '/linkdir/new.txt', 'bad'))
  assert(not pcall(sys.spawn, {'echo', 'bad'}, dir .. '/linkdir/new.txt'))
  assert(not io.open(outside .. '/new.txt'), 'nothing is created through a linked directory')
  command('ln', outside .. '/keep', dir .. '/hard.txt')
  assert(not pcall(sys.spawn, {'echo', 'bad'}, dir .. '/hard.txt'))
  assert(read(outside .. '/keep') == 'untouched')
  local pid = sys.spawn({'echo', 'spawned'}, dir .. '/spawn.log')
  assert(select(2, sys.wait(pid, true)) == 0)
  assert(read(dir .. '/spawn.log') == 'spawned\n')
  assert(not pcall(sys.spawn, {'echo', 'again'}, dir .. '/spawn.log'))
  local w = files.writer(dir .. '/writer.txt')
  w:write('a')
  w:write('b')
  w:close()
  assert(read(dir .. '/writer.txt') == 'ab')
  assert(not pcall(files.writer, dir .. '/writer.txt'))
  assert(not pcall(files.writer, dir .. '/link.txt'))
  assert(read(outside .. '/keep') == 'untouched')
end

local function testFileIO()
  local path = tmp .. '/mailbox'
  files.writeAtomic(path, 'old')
  local old = assert(io.open(path))
  files.writeAtomic(path, 'new')
  assert(read(path) == 'new' and old:read('*a') == 'old')
  assert(old:close())
  math.randomseed(353)
  local collision = path .. '.tmp.' .. ffi.C.getpid() .. '.' .. math.random(0, 0x7fffffff)
  command('ln', '-s', path, collision)
  math.randomseed(353)
  assert(not pcall(files.writeAtomic, path, 'partial'))
  assert(read(path) == 'new')
  command('test', '-L', collision)
  assert(os.remove(collision))
  command('mkdir', tmp .. '/directory')
  assert(not pcall(files.writeAtomic, tmp .. '/directory', 'never published'))
  local ok, leftovers = sys.run({'find', tmp, '-name', '*.tmp.*', '-print'})
  assert(ok and leftovers == '')

  write(path, '{"id":1}\n{"id"')
  local records, cursor = files.readJsonl(path, 0)
  assert(#records == 1 and records[1].id == 1 and cursor == 1)
  local unchanged, same = files.readJsonl(path, cursor)
  assert(#unchanged == 0 and same == cursor)
  write(path, ':2}\n', 'ab')
  records, cursor = files.readJsonl(path, cursor)
  assert(#records == 1 and records[1].id == 2 and cursor == 2)
end

local ok, err = xpcall(function()
  testJson()
  testProcesses()
  testState()
  testOwn()
  testCapture()
  testExclusive()
  testFileIO()
end, debug.traceback)
command('rm', '-rf', '--', tmp)
assert(ok, err)
print('conductor foundations passed')
