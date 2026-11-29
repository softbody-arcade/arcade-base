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

local encoded, serial={},0
jsonEncode=function(v) serial=serial+1; local key='json'..serial; encoded[key]=v; return key end
local prefix='settings/arcade-playtest/'
package.preload['arcadePlaytest/suites/conducted']=function() return function(h) local steps={h.action('one',function(c) c.pass('ok') end),h.ask('ask','?')}; steps.required={you={'ready'}}; steps.cleanup=function() cleaned=cleaned+1 end; return steps end end
files={}; local started,err=ext.run('conducted',{invocation='i1',run='r',launch='L',defaults={step=120,ask=300}})
assert(started==true and not err and files[prefix..'conducted.txt']:match(' invocation i1\n'))
local meta=encoded[files[prefix..'meta.json']]; assert(meta.run=='r' and meta.launch=='L' and meta.invocation=='i1' and meta.required.you[1]=='ready' and meta.timeoutSum==420)
ext.onUpdate(0); local linekey=files[prefix..'conducted.lines.jsonl']:match('([^\n]+)'); local line=encoded[linekey]; assert(line.run=='r' and line.launch=='L' and line.invocation=='i1' and line.kind=='pass')
local existing=files[prefix..'conducted.txt']; started,err=ext.run('missing',{invocation='i2'}); assert(started==false and err and files[prefix..'conducted.txt']==existing)
local before=cleaned; ext.stop('lease'); local outcome=encoded[files[prefix..'outcome.json']]; assert(outcome.run=='r' and outcome.launch=='L' and outcome.invocation=='i1' and outcome.outcome=='stopped' and outcome.reason=='lease' and cleaned==before+1)
ext.run('conducted',{invocation='i1',run='r',launch='L'}); ext.onExtensionUnloaded(); outcome=encoded[files[prefix..'outcome.json']]; assert(outcome.reason=='unloaded')
files={}; ext.run('demo'); ext.onUpdate(0); ext.stop(); assert(not files[prefix..'meta.json'] and not files[prefix..'outcome.json'] and not files[prefix..'demo.lines.jsonl'])
socket={gettime=function() return 1700000000.123 end}
files={}; ext.run('demo',{invocation='i3',run='r',launch='L'}); ext.onUpdate(0); ext.onUpdate(0); ext.onUpdate(2)
local timedLine=encoded[files[prefix..'demo.lines.jsonl']:match('([^\n]+)')]
assert(timedLine.at==1700000000.123)
socket=nil

print('extension tests passed')
