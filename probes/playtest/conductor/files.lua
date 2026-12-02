local ffi = require('ffi')
local bit = require('bit')
local json = require('json')

ffi.cdef[[
int openat(int dir, const char *path, int flags, ...);
int mkdirat(int dir, const char *path, unsigned int mode);
int unlinkat(int dir, const char *path, int flags);
int renameat(int srcdir, const char *src, int destdir, const char *dest);
int renameat2(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, unsigned int flags);
long write(int fd, const void *buf, unsigned long size);
int close(int fd);
int getpid(void);
char *strerror(int err);
struct arcade_statx {
  uint32_t mask, blksize;
  uint64_t attributes;
  uint32_t nlink, uid, gid;
  uint16_t mode, spare;
  uint64_t ino, size, blocks, attributesMask;
  uint64_t times[8];
  uint32_t rdevMajor, rdevMinor, devMajor, devMinor;
  uint64_t rest[14];
};
int statx(int dir, const char *path, int flags, unsigned int mask, struct arcade_statx *buf);
]]

local M, C = {}, ffi.C
local CWD, NOFOLLOW_STAT = -100, 0x100
local DIRECTORY, NOFOLLOW, CLOEXEC = 0x10000, 0x20000, 0x80000
local WRONLY, CREAT, EXCL = 1, 0x40, 0x80
local ENOENT, EINTR, EEXIST = 2, 4, 17
local TYPE, NLINK, INO = 1, 4, 0x100
local EMPTY_PATH, REMOVEDIR, ENOTEMPTY = 0x1000, 0x200, 39
local dirFlags = bit.bor(DIRECTORY, NOFOLLOW, CLOEXEC)
local tempFlags = bit.bor(WRONLY, CREAT, EXCL, NOFOLLOW, CLOEXEC)
local newFlags = tempFlags
local privateFile = ffi.new('unsigned int', 384)

local function check(result, path)
  if result < 0 then error(path .. ': ' .. ffi.string(C.strerror(ffi.errno())), 2) end
  return result
end

local function component(name)
  assert(type(name) == 'string' and name ~= '' and name ~= '.' and name ~= '..'
    and not name:find('[/%z]'), 'invalid path component')
  return name
end

local function withDirs(fn)
  local fds = {}
  local function openDir(parent, name, create)
    local fd = C.openat(parent, name, dirFlags)
    if fd < 0 and ffi.errno() == ENOENT and create then
      if C.mkdirat(parent, name, 448) < 0 and ffi.errno() ~= EEXIST then check(-1, name) end
      fd = C.openat(parent, name, dirFlags)
    end
    fds[#fds + 1] = check(fd, name)
    return fd
  end
  local ok, result = pcall(fn, openDir)
  for i = #fds, 1, -1 do C.close(fds[i]) end
  if not ok then error(result, 2) end
  return result
end

local function walk(openDir, path)
  assert(path ~= '' and not path:find('\0', 1, true), 'invalid directory path')
  local fd = openDir(CWD, path:sub(1, 1) == '/' and '/' or '.')
  for part in path:gmatch('[^/]+') do
    if part ~= '.' then fd = openDir(fd, component(part)) end
  end
  return fd
end

local function checkFile(dir, name)
  local info = ffi.new('struct arcade_statx[1]')
  local mask = bit.bor(TYPE, NLINK)
  local result = C.statx(dir, name, NOFOLLOW_STAT, mask, info)
  if result < 0 and ffi.errno() == ENOENT then return end
  check(result, name)
  assert(bit.band(info[0].mask, mask) == mask and bit.band(info[0].mode, 0xf000) == 0x8000
    and info[0].nlink == 1, name .. ': expected a regular single-link file')
end

local function writeAll(fd, text, label)
  local buffer = ffi.cast('const char *', text)
  local offset = 0
  while offset < #text do
    local count = tonumber(C.write(fd, buffer + offset, #text - offset))
    if count < 0 and ffi.errno() ~= EINTR then check(count, label) end
    assert(count ~= 0, label .. ': short write')
    if count > 0 then offset = offset + count end
  end
end

local function closeChecked(fd, label)
  if C.close(fd) < 0 then return false, label .. ': ' .. ffi.string(C.strerror(ffi.errno())) end
  return true
end

local function replace(dir, name, text, exclusive)
  assert(type(text) == 'string', 'expected file contents')
  local temp = name .. '.tmp.' .. C.getpid() .. '.' .. math.random(0, 0x7fffffff)
  local fd = check(C.openat(dir, temp, tempFlags, privateFile), temp)
  local ok, err = pcall(writeAll, fd, text, temp)
  local closed, closeError = closeChecked(fd, temp)
  if not closed and ok then ok, err = false, closeError end
  if ok then
    local result
    if exclusive then result = C.renameat2(dir,temp,dir,name,1) else result = C.renameat(dir,temp,dir,name) end
    if result < 0 then ok, err = false, name .. ': ' .. ffi.string(C.strerror(ffi.errno())) end
  end
  if not ok then
    C.unlinkat(dir, temp, 0)
    error(err, 2)
  end
  return true
end

function M.writeAtomic(path, text)
  local parent, name = path:match('^(.*)/([^/]*)$')
  if not parent then parent, name = '.', path elseif parent == '' then parent = '/' end
  component(name)
  return withDirs(function(openDir)
    return replace(walk(openDir, parent), name, text)
  end)
end

local function splitPath(path)
  local parent, name = path:match('^(.*)/([^/]*)$')
  if not parent then parent, name = '.', path elseif parent == '' then parent = '/' end
  return parent, component(name)
end

function M.openNew(path)
  local parent, name = splitPath(path)
  return withDirs(function(openDir)
    return check(C.openat(walk(openDir, parent), name, newFlags, privateFile), path)
  end)
end

function M.createNew(path, text)
  assert(type(text) == 'string', 'expected file contents')
  local fd = M.openNew(path)
  local ok, err = pcall(writeAll, fd, text, path)
  local closed, closeError = closeChecked(fd, path)
  if not ok then error(err, 2) end
  if not closed then error(closeError, 2) end
  return true
end

function M.writer(path)
  local fd = M.openNew(path)
  local self = {}
  function self:write(...)
    for i = 1, select('#', ...) do writeAll(fd, tostring((select(i, ...))), path) end
    return true
  end
  function self:close()
    local closed, err = closeChecked(fd, path)
    if not closed then error(err, 2) end
    return true
  end
  return self
end

local function idOf(fd)
  local info = ffi.new('struct arcade_statx[1]')
  check(C.statx(fd, '', EMPTY_PATH, bit.bor(TYPE, INO), info), 'capture folder')
  local ino = tostring(info[0].ino):gsub('U?LL$', '')
  return ('%d:%d:%s'):format(tonumber(info[0].devMajor), tonumber(info[0].devMinor), ino)
end

function M.reportDirectory(path)
  return withDirs(function(openDir) return idOf(walk(openDir,path)) end)
end

local function reportFile(dir,name)
  checkFile(dir,name)
  local file, err, code = io.open('/proc/self/fd/' .. dir .. '/' .. name,'rb')
  if not file and code == ENOENT then return nil end
  assert(file,err)
  local data, why = file:read('*a')
  assert(file:close())
  return assert(data,why)
end

local function withReport(claim, checkOwner, fn)
  return withDirs(function(openDir)
    local dir = walk(openDir,claim.dir)
    assert(idOf(dir) == claim.identity,'report directory was replaced')
    if checkOwner then assert(reportFile(dir,'.report-owner') == claim.run,'report owner changed') end
    return fn(dir)
  end)
end

function M.claimReport(claim)
  return withReport(claim,false,function(dir)
    assert(reportFile(dir,'report.txt') == nil,'destination already contains a report')
    return replace(dir,'.report-owner',claim.run,true)
  end)
end

function M.stageReport(claim,name,text)
  return withReport(claim,true,function(dir) return replace(dir,component(name),text,true) end)
end

function M.restoreReport(claim,original,text)
  return withReport(claim,true,function(dir)
    local current = reportFile(dir,'report.txt')
    assert(current == nil or current == original,'report destination changed')
    return replace(dir,'report.txt',text,current == nil)
  end)
end

function M.publishReport(claim,original,candidate)
  return withReport(claim,true,function(dir)
    assert(reportFile(dir,'report.txt') == original,'provisional report was replaced')
    assert(reportFile(dir,'report.candidate') == candidate,'report candidate was replaced')
    check(C.renameat(dir,'report.candidate',dir,'report.txt'),'publish report')
    return true
  end)
end

local function captureParent(openDir, root, create)
  local fd = walk(openDir, root)
  return openDir(openDir(fd, 'screenshots', create), 'arcade-playtest', create)
end

function M.captureFolder(root, run, identity)
  component(run)
  return withDirs(function(openDir)
    local parent = captureParent(openDir, root, identity == nil)
    if identity == nil and C.mkdirat(parent, run, 448) < 0 then check(-1, 'capture folder ' .. run) end
    local id = idOf(openDir(parent, run))
    if identity ~= nil and id ~= identity then
      error('capture folder ' .. run .. ' is not the directory created for this run', 0)
    end
    return id
  end)
end

function M.captureId(root, run)
  component(run)
  local ok, result = pcall(withDirs, function(openDir)
    return idOf(openDir(captureParent(openDir, root, false), run))
  end)
  if ok then return result end
  return nil, tostring(result)
end

function M.removeCapture(root, run, identity)
  component(run)
  assert(type(identity) == 'string', 'expected a capture folder identity')
  local ok, result = pcall(withDirs, function(openDir)
    local parent = captureParent(openDir, root, false)
    if idOf(openDir(parent, run)) ~= identity then
      error('capture folder ' .. run .. ' is not the directory created for this run', 0)
    end
    if C.unlinkat(parent, run, REMOVEDIR) < 0 then
      if ffi.errno() == ENOTEMPTY or ffi.errno() == EEXIST then return false end
      check(-1, run)
    end
    return true
  end)
  if ok then return result end
  if tostring(result):find('No such file or directory', 1, true) then return true end
  error(result, 0)
end

function M.prepareOwn(ownRoot, run, suite)
  component(run)
  local names = {'join.json', 'mailbox.json', 'status.json', 'meta.json', 'requests.jsonl', 'outcome.json'}
  if suite ~= nil then
    assert(type(suite) == 'string' and suite:match('^[A-Za-z0-9_]+$'), 'invalid suite name')
    names[#names + 1] = suite .. '.lines.jsonl'
    names[#names + 1] = suite .. '.txt'
  end
  return withDirs(function(openDir)
    local root = walk(openDir, ownRoot)
    local settings = openDir(root, 'settings', true)
    local protocol = openDir(settings, 'arcade-playtest', true)
    for _, name in ipairs(names) do checkFile(protocol, name) end
    for _, name in ipairs(names) do replace(protocol, name, '') end
    return true
  end)
end

function M.readJsonl(path, cursor)
  cursor = cursor or 0
  local f = assert(io.open(path, 'rb'))
  local text, err = f:read('*a')
  assert(f:close())
  assert(text, err)
  local records, lineNumber = {}, 0
  local start = 1
  while true do
    local newline = text:find('\n', start, true)
    if not newline then break end
    lineNumber = lineNumber + 1
    if lineNumber > cursor then
      local value, reason = json.decode(text:sub(start, newline - 1))
      if reason then error(path .. ':' .. lineNumber .. ': ' .. reason) end
      records[#records + 1] = value
    end
    start = newline + 1
  end
  return records, math.max(cursor, lineNumber)
end

return M
