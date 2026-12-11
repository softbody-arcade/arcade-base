local ffi = require('ffi')
local bit = require('bit')
local json = require('json')

ffi.cdef[[
int openat(int dir, const char *path, int flags, ...);
int mkdirat(int dir, const char *path, unsigned int mode);
int unlinkat(int dir, const char *path, int flags);
int symlinkat(const char *target, int dir, const char *path);
long readlinkat(int dir, const char *path, char *buf, unsigned long size);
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
local WRONLY, CREAT, EXCL, NONBLOCK = 1, 0x40, 0x80, 0x800
local ENOENT, EINTR, EEXIST, ENOTDIR, EINVAL, ELOOP = 2, 4, 17, 20, 22, 40
local TYPE, NLINK, INO = 1, 4, 0x100
local EMPTY_PATH, REMOVEDIR, ENOTEMPTY = 0x1000, 0x200, 39
local dirFlags = bit.bor(DIRECTORY, NOFOLLOW, CLOEXEC)
local tempFlags = bit.bor(WRONLY, CREAT, EXCL, NOFOLLOW, CLOEXEC)
local newFlags = tempFlags
local readFlags = bit.bor(NOFOLLOW, CLOEXEC, NONBLOCK)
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
  local function openDir(parent, name, create, optional)
    local fd = C.openat(parent, name, dirFlags)
    if fd < 0 and ffi.errno() == ENOENT and create then
      if C.mkdirat(parent, name, 448) < 0 and ffi.errno() ~= EEXIST then check(-1, name) end
      fd = C.openat(parent, name, dirFlags)
    end
    if fd < 0 and optional then
      local err = ffi.errno()
      if err == ENOENT or err == ENOTDIR or err == ELOOP then return end
    end
    fds[#fds + 1] = check(fd, name)
    return fd
  end
  local ok, result = pcall(fn, openDir)
  for i = #fds, 1, -1 do C.close(fds[i]) end
  if not ok then error(result, 2) end
  return result
end

local function walk(openDir, path, optional)
  assert(path ~= '' and not path:find('\0', 1, true), 'invalid directory path')
  local fd = openDir(CWD, path:sub(1, 1) == '/' and '/' or '.')
  for part in path:gmatch('[^/]+') do
    if part ~= '.' then fd = openDir(fd, component(part), false, optional) end
    if not fd then return end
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

function M.writeAtomic(path, text, exclusive)
  local parent, name = path:match('^(.*)/([^/]*)$')
  if not parent then parent, name = '.', path elseif parent == '' then parent = '/' end
  component(name)
  return withDirs(function(openDir)
    return replace(walk(openDir, parent), name, text, exclusive)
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

local function reportFile(dir, name, limit)
  local fd = C.openat(dir, name, readFlags)
  if fd < 0 then
    local err = ffi.errno()
    if err == ENOENT then return end
    if err == ELOOP then return false end
    check(fd, name)
  end
  local ok, data = pcall(function()
    local info = ffi.new('struct arcade_statx[1]')
    check(C.statx(fd, '', EMPTY_PATH, bit.bor(TYPE, NLINK), info), name)
    if bit.band(info[0].mode, 0xf000) ~= 0x8000 or info[0].nlink ~= 1 then return false end
    local file = assert(io.open('/proc/self/fd/' .. fd, 'rb'))
    local text, err = file:read(limit or '*a')
    assert(file:close())
    assert(not err, err)
    return text or ''
  end)
  C.close(fd)
  if not ok then error(data, 2) end
  return data
end

local function storageName(claim) return '.report-' .. component(claim.key) end
local function reportTarget(claim) return storageName(claim) .. '/report.txt' end
local function ownerContents(claim) return claim.run .. '\n' .. claim.key end

local function publicReport(dir, target)
  local size = #target + 1
  local link = ffi.new('char[?]', size)
  local count = C.readlinkat(dir, 'report.txt', link, size)
  if count < 0 then
    local err = ffi.errno()
    if err == ENOENT then return nil end
    if err == EINVAL then return false end
    check(count, 'read report.txt')
  end
  return count == #target and ffi.string(link, count) == target
end

local function withReport(claim, claiming, fn)
  return withDirs(function(openDir)
    local dir = walk(openDir, claim.dir, true)
    if not dir or idOf(dir) ~= claim.identity then return end
    if not claiming and reportFile(dir, '.report-owner') ~= ownerContents(claim) then return end
    return fn(dir, openDir)
  end)
end

local function reportHeader(claim) return 'Run: ' .. claim.run .. '\n' end

local function forRun(text, claim)
  local header = reportHeader(claim)
  return type(text) == 'string' and text:sub(1, #header) == header
end

function M.claimReport(claim)
  return assert(withReport(claim, true, function(dir)
    assert(publicReport(dir, reportTarget(claim)) == nil, 'destination already contains a report')
    return replace(dir, '.report-owner', ownerContents(claim), true)
  end), 'report directory was replaced')
end

function M.stageReport(claim, name, text)
  assert(forRun(text, claim), 'report does not identify its run')
  return assert(withReport(claim, false, function(dir, openDir)
    local initial = name == 'report.txt'
    local target = reportTarget(claim)
    if initial then assert(publicReport(dir, target) == nil, 'destination already contains a report') end
    local storage = openDir(dir, storageName(claim), initial)
    replace(storage, component(name), text, true)
    if initial then check(C.symlinkat(target, dir, 'report.txt'), 'publish initial report') end
    return true
  end), 'report claim was lost')
end

function M.reportPublication(claim, original)
  return withReport(claim, false, function(dir, openDir)
    local storage = openDir(dir, storageName(claim), false, true)
    local text
    if storage then text = reportFile(storage, 'report.txt', #original + 1) end
    if text ~= nil and not forRun(text, claim) then return end
    local public = publicReport(dir, reportTarget(claim))
    if text == nil or text == original then return public == false and 'detached' or 'pending' end
    return public == nil and 'unlinked' or 'final'
  end)
end

function M.reportLocation(claim)
  return withReport(claim, false, function(dir, openDir)
    local storage = openDir(dir, storageName(claim), false, true)
    if not storage or reportFile(storage, 'report.txt', #reportHeader(claim)) ~= reportHeader(claim) then return end
    local target = reportTarget(claim)
    if publicReport(dir, target) then return 'report.txt' end
    return target
  end)
end

function M.restoreReport(claim, original, text)
  assert(forRun(text, claim), 'report does not identify its run')
  return assert(withReport(claim, false, function(dir, openDir)
    local storage = openDir(dir, storageName(claim), true)
    local current = reportFile(storage, 'report.txt')
    if current == nil or current == original then
      replace(storage, 'report.txt', text, current == nil)
    else
      assert(forRun(current, claim), 'retained report does not identify its run')
    end
    local target = reportTarget(claim)
    if publicReport(dir, target) == nil and C.symlinkat(target, dir, 'report.txt') < 0
      and ffi.errno() ~= EEXIST then check(-1, 'restore report link') end
    return true
  end), 'report claim was lost')
end

function M.publishReport(claim, original, candidate)
  return assert(withReport(claim, false, function(dir, openDir)
    local storage = openDir(dir, storageName(claim))
    assert(reportFile(storage, 'report.txt') == original, 'provisional report was replaced')
    assert(reportFile(storage, 'report.candidate') == candidate, 'report candidate was replaced')
    assert(publicReport(dir, reportTarget(claim)), 'public report entry changed')
    check(C.renameat(storage, 'report.candidate', storage, 'report.txt'), 'publish report')
    return true
  end), 'report claim was lost')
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
