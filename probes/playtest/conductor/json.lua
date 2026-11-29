local M = {null = {}}
local array = {}
local escape = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
  ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}

local function quote(s)
  return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
    return escape[c] or string.format('\\u%04x', c:byte())
  end) .. '"'
end

local function encode(v, seen)
  if v == M.null then return 'null' end
  local kind = type(v)
  if kind == 'string' then return quote(v) end
  if kind == 'boolean' then return tostring(v) end
  if kind == 'number' then
    assert(v == v and math.abs(v) ~= math.huge, 'non-finite JSON number')
    return string.format('%.17g', v)
  end
  assert(kind == 'table' and not seen[v], 'invalid or cyclic JSON value')
  seen[v] = true
  local items = {}
  local count, max = 0, 0
  for k in pairs(v) do
    count = count + 1
    if type(k) == 'number' then
      assert(k >= 1 and k == math.floor(k), 'invalid JSON array index')
      max = math.max(max, k)
    end
  end
  local isArray = max > 0 or getmetatable(v) == array
  if isArray then
    assert(count == max, 'mixed or sparse JSON array')
    for i = 1, max do items[i] = encode(v[i], seen) end
  else
    for k, value in pairs(v) do
      assert(type(k) == 'string', 'invalid JSON object key')
      items[#items + 1] = quote(k) .. ':' .. encode(value, seen)
    end
  end
  seen[v] = nil
  if isArray then return '[' .. table.concat(items, ',') .. ']' end
  return '{' .. table.concat(items, ',') .. '}'
end

function M.encode(value)
  return encode(value, {})
end

local function utf8(code)
  local char, floor = string.char, math.floor
  if code < 128 then return char(code) end
  if code < 2048 then return char(192 + floor(code / 64), 128 + code % 64) end
  if code < 65536 then
    return char(224 + floor(code / 4096), 128 + floor(code / 64) % 64, 128 + code % 64)
  end
  return char(240 + floor(code / 262144), 128 + floor(code / 4096) % 64,
    128 + floor(code / 64) % 64, 128 + code % 64)
end

local unescape = {['/'] = '/'}
for c, escaped in pairs(escape) do unescape[escaped:sub(2)] = c end
local literals = {['true'] = true, ['false'] = false, ['null'] = M.null}

local function parse(s)
  local pos = 1
  local function fail(message)
    error(message .. ' at byte ' .. pos, 0)
  end
  local function skipSpace()
    local _, last = s:find('^[ \t\r\n]*', pos)
    pos = last + 1
  end
  local function take(token)
    if s:sub(pos, pos + #token - 1) ~= token then return false end
    pos = pos + #token
    return true
  end
  local function hexQuad()
    local digits = s:match('^(%x%x%x%x)', pos)
    if not digits then fail('expected four hex digits') end
    pos = pos + 4
    return tonumber(digits, 16)
  end
  local function readString()
    if not take('"') then fail('expected string') end
    local parts = {}
    while true do
      local at = s:find('[%z\1-\31\\"]', pos)
      if not at then fail('unterminated string') end
      parts[#parts + 1] = s:sub(pos, at - 1)
      pos = at
      if take('"') then return table.concat(parts) end
      if not take('\\') then fail('unescaped control character') end
      local c = s:sub(pos, pos)
      pos = pos + 1
      if c == 'u' then
        local code = hexQuad()
        if code >= 0xd800 and code <= 0xdbff then
          if not take('\\u') then fail('missing low surrogate') end
          local low = hexQuad()
          if low < 0xdc00 or low > 0xdfff then fail('invalid low surrogate') end
          code = 0x10000 + (code - 0xd800) * 1024 + low - 0xdc00
        elseif code >= 0xdc00 and code <= 0xdfff then
          fail('unexpected low surrogate')
        end
        parts[#parts + 1] = utf8(code)
      else
        if not unescape[c] then fail('invalid string escape') end
        parts[#parts + 1] = unescape[c]
      end
    end
  end
  local function readNumber()
    local start = pos
    take('-')
    local function digits()
      local _, last = s:find('^%d+', pos)
      if not last then fail('expected digit') end
      pos = last + 1
    end
    if not take('0') then digits() end
    if take('.') then digits() end
    if take('e') or take('E') then
      if not take('-') then take('+') end
      digits()
    end
    local n = tonumber(s:sub(start, pos - 1))
    if not n or math.abs(n) == math.huge then fail('number out of range') end
    return n
  end
  local function readValue()
    skipSpace()
    local c = s:sub(pos, pos)
    if c == '"' then return readString() end
    if c == '-' or c:match('%d') then return readNumber() end
    for token, value in pairs(literals) do if take(token) then return value end end
    if c ~= '[' and c ~= '{' then fail('expected JSON value') end
    local isArray = c == '['
    local result = isArray and setmetatable({}, array) or {}
    local closing = isArray and ']' or '}'
    pos = pos + 1
    skipSpace()
    if take(closing) then return result end
    repeat
      if isArray then
        result[#result + 1] = readValue()
      else
        skipSpace()
        local key = readString()
        skipSpace()
        if not take(':') then fail('expected colon') end
        result[key] = readValue()
      end
      skipSpace()
      if take(closing) then return result end
    until not take(',')
    fail('expected comma or ' .. closing)
  end
  local result = readValue()
  skipSpace()
  if pos <= #s then fail('unexpected trailing data') end
  return result
end

function M.decode(s)
  local ok, result = pcall(parse, s)
  if ok then return result end
  return nil, result
end

return M
