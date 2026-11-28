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
print('extension tests passed')
