local M = {}

function M.argValue(args, flag)
  for i, arg in ipairs(args) do
    if arg == flag then return args[i + 1] end
  end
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
  if req.kind ~= 'own' and req.kind ~= 'extra' then return false, 'malformed request' end
  if (req.expires > 0 and ctx.now >= req.expires) or (req.expires == 0 and not ctx.leaseOk) then return false, 'expired' end
  local args = ctx.args or {}
  if M.argValue(args, '-arcadeLaunch') ~= req.launch then return false, 'launch mismatch' end
  for _, arg in ipairs(args) do
    if arg == '-mcpremote' then return false, 'mcpremote' end
  end
  if ctx.launcherIp ~= nil and ctx.launcherIp ~= '127.0.0.1' then return false, 'launcherIp' end
  if (ctx.launcherPort or 4444) ~= req.launcherPort then return false, 'launcherPort' end
  return true
end

return M
