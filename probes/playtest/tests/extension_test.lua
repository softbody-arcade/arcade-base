package.path='probes/playtest/client/lua/ge/extensions/?.lua;'..package.path
local files, handlers, removed, statuses = {}, {}, {}, {}
log=function() end; writeFile=function(p,s) files[p]=s end; ui_message=function() end
jsonEncode=function(v) return 'encoded' end; jsonDecode=function() return {} end
guihooks={trigger=function(_,s) statuses[#statuses+1]=s end}
AddEventHandler=function(e,f,source) assert(source=='arcadePlaytest'); handlers[e]=f end
RemoveEventHandler=function(e,source) assert(source=='arcadePlaytest'); removed[e]=true end
TriggerServerEvent=function() end
local cleaned=0
package.preload['arcadePlaytest/suites/demo']=function() return function(h) local steps={h.action('listen',function(c) c.listen('event',function() end); c.pass('check','ok') end),h.wait('wait',2)}; steps.cleanup=function() cleaned=cleaned+1 end; return steps end end
local ext=require('arcadePlaytest')
ext.run('../bad'); assert(next(files)==nil)
ext.run('demo'); ext.onUpdate(0); assert(handlers.event); ext.stop(); assert(removed.event)
assert(files['settings/arcade-playtest/demo.txt']:find('PASS check: ok',1,true))
assert(files['settings/arcade-playtest/demo.txt']:find('Summary: 1 PASS',1,true))
ext.run('demo'); ext.onUpdate(0); ext.onExtensionUnloaded(); assert(removed.event and cleaned==2)
local required=0
for _,name in ipairs({'bad-name','..'}) do
 package.preload['arcadePlaytest/suites/'..name]=function() required=required+1; return {} end
 files={}; ext.run(name); assert(required==0 and next(files)==nil)
end
ext.run('demo'); assert(files['settings/arcade-playtest/demo.txt']:match('^Suite demo started %d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d\n'))
ext.onUpdate(0); assert(files['settings/arcade-playtest/demo.txt']:find('PASS check',1,true)); ext.run('demo'); assert(not files['settings/arcade-playtest/demo.txt']:find('PASS check',1,true)); ext.stop()
package.preload['arcadePlaytest/suites/nested']=function() local steps={{name='one',poll=function(c) c.pass('one'); return true end}}; steps.cleanup=function() ext.run('demo') end; return steps end
local demoBefore=files['settings/arcade-playtest/demo.txt']
ext.run('nested'); ext.onUpdate(0); ext.onUpdate(0)
assert(files['settings/arcade-playtest/nested.txt']:find('Summary: 1 PASS',1,true))
assert(files['settings/arcade-playtest/demo.txt']==demoBefore)
local sent
TriggerServerEvent=function(e,p) sent=p end
package.preload['arcadePlaytest/suites/send']=function() return {{name='send',enter=function(c) c.send('event') end}} end
ext.run('send'); ext.onUpdate(0); assert(sent=='')

local modeName, modeValue
setExtensionUnloadMode=function(name,mode) modeName,modeValue=name,mode end
ext.onExtensionLoaded(); assert(modeName=='arcadePlaytest' and modeValue=='manual')
ext.onExtensionUnloaded(); assert(modeName=='arcadePlaytest' and modeValue=='auto')
package.preload['arcadePlaytest/suites/questions']=function() return function(h) return {h.ask('one','?',10)} end end
ext.run('questions'); ext.onUpdate(0); ext.answer('pass','wrong',2); assert(statuses[#statuses].question=='?'); ext.answer('pass','right',1); assert(not statuses[#statuses].question)
setExtensionUnloadMode=nil
assert(pcall(ext.onExtensionLoaded) and pcall(ext.onExtensionUnloaded))

print('extension tests passed')
