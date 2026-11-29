local engine = require('arcadePlaytest/runner')
local M = {}
local contents, path, conducted, lineContents, linesPath
local runner
local function publishOutcome()
  if conducted and not runner.running then
    writeFile('settings/arcade-playtest/outcome.json',jsonEncode({run=conducted.run,launch=conducted.launch,invocation=conducted.invocation,outcome=runner.outcome,reason=runner.stopReason}))
    conducted=nil
  end
end
local env = {
  line=function(line,record) log('I','arcade-playtest',line); contents=contents..line..'\n'; writeFile(path,contents); if conducted and record then record.run=conducted.run; record.launch=conducted.launch; record.invocation=conducted.invocation; lineContents=lineContents..jsonEncode(record)..'\n'; writeFile(linesPath,lineContents) end end,
  now=function() if type(socket)=='table' and type(socket.gettime)=='function' then return socket.gettime() end; return os.time() end,
  status=function(s) guihooks.trigger('ArcadePlaytestStatus',s) end,
  listen=function(e,fn) AddEventHandler(e,fn,'arcadePlaytest') end,
  remove=function(e) RemoveEventHandler(e,'arcadePlaytest') end,
  send=function(e,p) TriggerServerEvent(e,p==nil and '' or (type(p)=='string' and p or jsonEncode(p))) end,
  decode=function(s) return jsonDecode(s) end,
  toast=function(s,ttl) ui_message(s,ttl or 10,'arcade-playtest') end,
}
runner=engine.new(env)
function M.run(name, opts)
  if runner:finishing() then log('E','arcade-playtest','run() during suite cleanup is ignored'); return false, 'run during cleanup' end
  if type(name)~='string' or not name:match('^[%w_]+$') then log('E','arcade-playtest','Invalid suite name'); return false, 'Invalid suite name' end
  local module='arcadePlaytest/suites/'..name
  package.loaded[module]=nil
  local ok, suite=pcall(require,module)
  if ok and type(suite)=='function' then ok,suite=pcall(suite,engine.helpers) end
  if not ok or type(suite)~='table' then local err='Unable to load suite: '..tostring(suite); log('E','arcade-playtest',err); return false,err end
  runner:stop(); publishOutcome()
  conducted=opts and opts.invocation and opts or nil
  lineContents=''; linesPath='settings/arcade-playtest/'..name..'.lines.jsonl'
  path='settings/arcade-playtest/'..name..'.txt'
  contents='Suite '..name..' started '..os.date('%Y-%m-%d %H:%M:%S')..(conducted and ' invocation '..conducted.invocation or '')..'\n'
  writeFile(path,contents)
  if conducted then
    local sum=0
    for _,step in ipairs(suite) do if type(step)=='table' then local timeout=step.timeout; if timeout==nil and opts.defaults then timeout=step.ask and opts.defaults.ask or opts.defaults.step end; sum=sum+(tonumber(timeout) or 0) end end
    writeFile('settings/arcade-playtest/meta.json',jsonEncode({run=opts.run,launch=opts.launch,invocation=opts.invocation,required=suite.required or {},timeoutSum=sum}))
    writeFile(linesPath,'')
  end
  runner:start(name,suite,opts); publishOutcome()
  return true
end
function M.onUpdate(dt) runner:update(dt); publishOutcome() end
function M.answer(answer,note,index) runner:answer(answer,note,index) end
function M.status() if runner.steps then runner:status() end end
function M.stop(reason) runner:stop(reason); publishOutcome() end
function M.progress() return runner:progress() end
function M.onExtensionLoaded()
  if type(setExtensionUnloadMode)=="function" then setExtensionUnloadMode("arcadePlaytest", "manual") end
end
function M.onExtensionUnloaded()
  runner:stop('unloaded'); publishOutcome()
  if type(setExtensionUnloadMode)=="function" then setExtensionUnloadMode("arcadePlaytest", "auto") end
end
return M
