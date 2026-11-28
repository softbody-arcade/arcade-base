local engine = require('arcadePlaytest/runner')
local M = {}
local contents, path
local env = {
  line=function(line) log('I','arcade-playtest',line); contents=contents..line..'\n'; writeFile(path,contents) end,
  status=function(s) guihooks.trigger('ArcadePlaytestStatus',s) end,
  listen=function(e,fn) AddEventHandler(e,fn,'arcadePlaytest') end,
  remove=function(e) RemoveEventHandler(e,'arcadePlaytest') end,
  send=function(e,p) TriggerServerEvent(e,p==nil and '' or (type(p)=='string' and p or jsonEncode(p))) end,
  decode=function(s) return jsonDecode(s) end,
  toast=function(s,ttl) ui_message(s,ttl or 10,'arcade-playtest') end,
}
local runner=engine.new(env)
function M.run(name)
  if runner:finishing() then log('E','arcade-playtest','run() during suite cleanup is ignored'); return end
  if type(name)~='string' or not name:match('^[%w_]+$') then log('E','arcade-playtest','Invalid suite name'); return end
  local module='arcadePlaytest/suites/'..name
  package.loaded[module]=nil
  local ok, suite=pcall(require,module)
  if ok and type(suite)=='function' then ok,suite=pcall(suite,engine.helpers) end
  if not ok or type(suite)~='table' then log('E','arcade-playtest','Unable to load suite: '..tostring(suite)); return end
  runner:stop()
  path='settings/arcade-playtest/'..name..'.txt'
  contents='Suite '..name..' started '..os.date('%Y-%m-%d %H:%M:%S')..'\n'
  writeFile(path,contents)
  runner:start(name,suite)
end
function M.onUpdate(dt) runner:update(dt) end
function M.answer(answer,note,index) runner:answer(answer,note,index) end
function M.status() if runner.steps then runner:status() end end
function M.stop() runner:stop() end
function M.onExtensionLoaded()
  if type(setExtensionUnloadMode)=="function" then setExtensionUnloadMode("arcadePlaytest", "manual") end
end
function M.onExtensionUnloaded()
  runner:stop()
  if type(setExtensionUnloadMode)=="function" then setExtensionUnloadMode("arcadePlaytest", "auto") end
end
return M
