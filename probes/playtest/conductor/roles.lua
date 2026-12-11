local json = require('json')
local M = {}

function M.parse(text, maxExtra)
  if text == nil then return {{role='you', kind='own', auth='account', late=false, start='synced', name='own'}} end
  local declaration, err = json.decode(text)
  if type(declaration) ~= 'table' or declaration == json.null or getmetatable(declaration) then
    return nil, err or 'expected a role declaration object'
  end
  local result, own, extras = {}, 0, 0
  for name, options in pairs(declaration) do
    if not name:match('^[a-z][a-z0-9_]*$') then return nil, 'invalid role name: ' .. name end
    if type(options) == 'string' then options = {kind=options} end
    if type(options) ~= 'table' or (options.kind ~= 'own' and options.kind ~= 'extra') then
      return nil, name .. ': expected own or extra'
    end
    if options.late ~= nil and type(options.late) ~= 'boolean' then return nil, name .. ': invalid late flag' end
    if options.start ~= nil and (type(options.start) ~= 'string' or options.start == '') then
      return nil, name .. ': invalid start point'
    end
    local auth = options.auth
    if auth == nil then auth = options.kind == 'own' and 'account' or 'guest' end
    if auth ~= 'guest' and auth ~= 'account' then return nil, name .. ': expected guest or account authentication' end
    if options.kind == 'extra' and auth ~= 'guest' then return nil, name .. ': extra roles require guest authentication' end
    result[#result + 1] = {role=name, kind=options.kind, auth=auth, late=options.late or false, start=options.start or 'synced'}
  end
  table.sort(result, function(a,b) return a.role < b.role end)
  for _, role in ipairs(result) do
    if role.kind == 'own' then
      own = own + 1
      role.name = 'own'
    else
      extras = extras + 1
      role.slot, role.name = extras, 'slot' .. extras
    end
  end
  if own ~= 1 then return nil, 'expected exactly one own role' end
  if extras > math.min(2, maxExtra or 2) then return nil, 'too many extra roles' end
  return result
end

return M
