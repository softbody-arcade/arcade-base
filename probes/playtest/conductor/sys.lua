local ffi = require('ffi')
local bit = require('bit')
ffi.cdef[[
struct arcade_timespec { long tv_sec; long tv_nsec; };
int clock_gettime(int clock, struct arcade_timespec *time);
int nanosleep(const struct arcade_timespec *req, struct arcade_timespec *rem);
int fork(void);
int setpgid(int pid, int pgid);
int open(const char *path, int flags, ...);
int execvp(const char *file, char *const argv[]);
void _exit(int status);
int dup2(int oldfd, int newfd);
int fileno(void *stream);
int close(int fd);
int waitpid(int pid, int *status, int options);
int kill(int pid, int signal);
char *strerror(int err);
]]

local M, C = {}, ffi.C
local ESRCH, EINTR, EACCES = 3, 4, 13

local function check(result, name)
  if result < 0 then error(name .. ': ' .. ffi.string(C.strerror(ffi.errno())), 2) end
  return result
end

local function clock(id)
  local time = ffi.new('struct arcade_timespec[1]')
  check(C.clock_gettime(id, time), 'clock_gettime')
  return tonumber(time[0].tv_sec), tonumber(time[0].tv_nsec)
end

function M.now()
  local seconds, ns = clock(0)
  return seconds + math.floor(ns / 1e6) / 1000
end

function M.mono()
  local seconds, ns = clock(1)
  return seconds + ns / 1e9
end

function M.sleep(s)
  assert(s >= 0 and s < math.huge, 'invalid sleep duration')
  local t = ffi.new('struct arcade_timespec[1]')
  t[0].tv_sec = math.floor(s)
  t[0].tv_nsec = math.floor((s - math.floor(s)) * 1e9)
  while C.nanosleep(t, t) < 0 do
    if ffi.errno() ~= EINTR then check(-1, 'nanosleep') end
  end
end

local function start(argv, fd)
  assert(type(argv) == 'table' and #argv > 0, 'expected command arguments')
  local args = ffi.new('char *[?]', #argv + 1)
  for i = 1, #argv do
    local word = argv[i]
    assert(type(word) == 'string' and not word:find('\0', 1, true), 'invalid command argument')
    args[i - 1] = ffi.cast('char *', word)
  end
  local pid = check(C.fork(), 'fork')
  if pid == 0 then
    if C.setpgid(0, 0) < 0 then C._exit(126) end
    if C.dup2(fd, 1) < 0 or C.dup2(fd, 2) < 0 then C._exit(126) end
    if fd > 2 then C.close(fd) end
    local input = C.open('/dev/null', 0)
    if input < 0 or C.dup2(input, 0) < 0 then C._exit(126) end
    if input ~= 0 then C.close(input) end
    C.execvp(argv[1], args)
    C._exit(ffi.errno() == 2 and 127 or 126)
  end
  if C.setpgid(pid, pid) < 0 then
    local err = ffi.errno()
    if err ~= EACCES and err ~= ESRCH then check(-1, 'setpgid') end
  end
  return pid
end

function M.spawn(argv, outPath)
  local fd = require('files').openNew(outPath)
  local ok, pid = pcall(start, argv, fd)
  ffi.C.close(fd)
  if not ok then error(pid, 2) end
  return pid
end

function M.wait(pid, block)
  assert(type(pid) == 'number' and pid > 0 and pid == math.floor(pid), 'expected a child PID')
  local status = ffi.new('int[1]')
  local result
  repeat
    result = C.waitpid(pid, status, block and 0 or 1)
  until result >= 0 or ffi.errno() ~= EINTR
  check(result, 'waitpid')
  if result == 0 then return false end
  local signal = bit.band(status[0], 0x7f)
  if signal ~= 0 then return true, 128 + signal end
  return true, bit.band(bit.rshift(status[0], 8), 0xff)
end

local function waitUntil(pid, deadline)
  while true do
    local done, code = M.wait(pid, false)
    if done then return code end
    local left = deadline - M.mono()
    if left <= 0 then return end
    M.sleep(math.min(left, 0.05))
  end
end

local function signalGroup(pid, signal)
  if C.kill(-pid, signal) < 0 and ffi.errno() ~= ESRCH then check(-1, 'kill process group') end
end

local function runTo(argv, limit, output, grace)
  if limit ~= nil then assert(limit >= 0 and limit < math.huge, 'invalid time limit') end
  grace = grace or 5
  assert(grace >= 0 and grace < math.huge, 'invalid grace')
  local pid = start(argv, check(C.fileno(output), 'fileno'))
  local code
  if limit then
    code = waitUntil(pid, M.mono() + limit)
    if code == nil then
      signalGroup(pid, 15)
      local exited = waitUntil(pid, M.mono() + grace)
      signalGroup(pid, 9)
      if exited == nil then M.wait(pid, true) end
      code = 'timeout'
    end
  else
    local _, status = M.wait(pid, true)
    code = status
  end
  assert(output:seek('set', 0))
  return code, assert(output:read('*a'))
end

function M.run(argv, limit, grace)
  local output = assert(io.tmpfile())
  local ok, code, text = pcall(runTo, argv, limit, output, grace)
  assert(output:close())
  if not ok then error(code, 2) end
  return code == 0, text, code
end

function M.serviceOwner()
  local source = assert(io.open('/dev/urandom', 'rb'))
  local bytes = source:read(12)
  assert(source:close())
  assert(bytes and #bytes == 12, 'could not generate managed service ownership marker')
  return (bytes:gsub('.', function(byte) return ('%02x'):format(byte:byte()) end))
end

local escapes = {['$'] = '$$', ['"'] = '\\"', ['\\'] = '\\\\',
  ['\n'] = '\\n', ['\t'] = '\\t', ['\r'] = '\\r'}

function M.systemdQuote(s)
  assert(not s:find('\0', 1, true), 'NUL in systemd argument')
  return '"' .. s:gsub('[%$"\\\1-\31\127]', function(c)
    return escapes[c] or string.format('\\x%02x', c:byte())
  end) .. '"'
end

return M
