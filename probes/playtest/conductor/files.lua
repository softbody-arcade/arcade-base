local ffi = require('ffi')
local bit = require('bit')
local json = require('json')

ffi.cdef[[
int openat(int dir, const char *path, int flags, ...);
int mkdirat(int dir, const char *path, unsigned int mode);
int unlinkat(int dir, const char *path, int flags);
int renameat(int srcdir, const char *src, int destdir, const char *dest);
long write(int fd, const void *buf, unsigned long size);
int close(int fd);
int getpid(void);
char *strerror(int err);
struct arcade_statx {
  uint32_t mask, blksize;
  uint64_t attributes;
  uint32_t nlink, uid, gid;
  uint16_t mode, spare;
  uint64_t rest[28];
};
int statx(int dir, const char *path, int flags, unsigned int mask, struct arcade_statx *buf);
]]

local M, C = {}, ffi.C
local CWD, NOFOLLOW_STAT = -100, 0x100
local DIRECTORY, NOFOLLOW, CLOEXEC = 0x10000, 0x20000, 0x80000
local WRONLY, CREAT, EXCL = 1, 0x40, 0x80
local ENOENT, EINTR, EEXIST = 2, 4, 17
local TYPE, NLINK = 1, 4
local dirFlags = bit.bor(DIRECTORY, NOFOLLOW, CLOEXEC)
local tempFlags = bit.bor(WRONLY, CREAT, EXCL, NOFOLLOW, CLOEXEC)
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

local function replace(dir, name, text)
  assert(type(text) == 'string', 'expected file contents')
  local temp = name .. '.tmp.' .. C.getpid() .. '.' .. math.random(0, 0x7fffffff)
  local fd = check(C.openat(dir, temp, tempFlags, privateFile), temp)
  local buffer = ffi.cast('const char *', text)
  local offset = 0
  local ok, err = pcall(function()
    while offset < #text do
      local count = tonumber(C.write(fd, buffer + offset, #text - offset))
      if count < 0 and ffi.errno() ~= EINTR then check(count, temp) end
      assert(count ~= 0, temp .. ': short write')
      if count > 0 then offset = offset + count end
    end
  end)
  local closed = C.close(fd)
  if closed < 0 and ok then ok, err = false, temp .. ': ' .. ffi.string(C.strerror(ffi.errno())) end
  if ok and C.renameat(dir, temp, dir, name) < 0 then
    ok, err = false, name .. ': ' .. ffi.string(C.strerror(ffi.errno()))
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
    local screenshots = openDir(root, 'screenshots', true)
    local captures = openDir(screenshots, 'arcade-playtest', true)
    openDir(captures, run, true)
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
