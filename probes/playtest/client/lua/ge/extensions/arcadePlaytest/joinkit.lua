local M = {}

function M.argValue(args, flag)
  for i, arg in ipairs(args) do
    if arg == flag then return args[i + 1] end
  end
end

function M.auth(req)
  if req.auth ~= nil then return req.auth end
  return req.kind == 'own' and 'account' or 'guest'
end

function M.validate(req, ctx)
  if req == nil then return false, 'no request' end
  if type(req) ~= 'table' then return false, 'malformed request' end
  for _, field in ipairs({'run', 'role', 'kind', 'launch', 'serverName', 'start'}) do
    if type(req[field]) ~= 'string' then return false, 'malformed request' end
  end
  for _, field in ipairs({'launcherPort', 'serverPort', 'expires'}) do
    if type(req[field]) ~= 'number' then return false, 'malformed request' end
  end
  for _, field in ipairs({'late', 'once'}) do
    if type(req[field]) ~= 'boolean' then return false, 'malformed request' end
  end
  for _, field in ipairs({'suite', 'invocation', 'resumeAt'}) do
    if req[field] ~= nil and type(req[field]) ~= 'string' then return false, 'malformed request' end
  end
  if req.expires < 0 or req.expires ~= req.expires or req.expires == math.huge or req.expires == -math.huge then return false, 'malformed request' end
  for _, field in ipairs({'launcherPort', 'serverPort'}) do
    local port = req[field]
    if port % 1 ~= 0 or port < 1 or port > 65535 then return false, 'malformed request' end
  end
  if req.kind ~= 'own' and req.kind ~= 'extra' then return false, 'malformed request' end
  local auth = M.auth(req)
  if auth ~= 'guest' and not (auth == 'account' and req.kind == 'own') then return false, 'malformed request' end
  if req.managed ~= nil and (req.managed ~= true or req.kind ~= 'own') then return false, 'malformed request' end
  if (req.expires > 0 and (type(ctx.now) ~= 'number' or ctx.now >= req.expires)) or (req.expires == 0 and not ctx.leaseOk) then return false, 'expired' end
  local args = ctx.args or {}
  if M.argValue(args, '-arcadeLaunch') ~= req.launch then return false, 'launch mismatch' end
  for _, arg in ipairs(args) do
    if arg == '-mcpremote' then return false, 'mcpremote' end
  end
  if ctx.launcherIp ~= nil and ctx.launcherIp ~= '127.0.0.1' then return false, 'launcherIp' end
  local launcherPort = ctx.launcherPort
  if launcherPort == nil then launcherPort = 4444 end
  if launcherPort ~= req.launcherPort then return false, 'launcherPort' end
  return true
end

return M
