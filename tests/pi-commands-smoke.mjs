// Load the extension through Pi's own loader when Pi is installed; no test-only runtime dependency.
import {execFileSync} from 'node:child_process';
import {realpathSync,existsSync} from 'node:fs';
import {dirname,join,resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
let loader;
try {
  const cli=realpathSync(execFileSync('/usr/bin/which',['pi'],{encoding:'utf8'}).trim());
  loader=process.env.AGENT_LINK_PI_LOADER||[join(dirname(cli),'core/extensions/loader.js'),join(dirname(cli),'../core/extensions/loader.js')].find(existsSync);
  if(!loader||!existsSync(loader))throw Error('loader not found');
} catch { console.log('SKIP: Pi extension host test (install Pi to run).');process.exit(0); }
const {loadExtensions,createExtensionRuntime}=await import(pathToFileURL(loader).href);
const assert=(value,message)=>{if(!value)throw Error(message)};
process.env.AGENT_LINK_ID='pi-commands-'+process.pid;
process.env.AGENT_LINK_WORKSPACE='pi-command-test';
delete process.env.AGENT_LINK_HERDR;
const messages=[],errors=[],runtime=createExtensionRuntime();
runtime.sendMessage=(message,options)=>messages.push({message,options});
const loaded=await loadExtensions([resolve('pi-extension/index.ts')],process.cwd(),undefined,runtime);
assert(!loaded.errors.length,JSON.stringify(loaded.errors));
const ext=loaded.extensions[0],command=ext.commands.get('link');
assert(command&&ext.tools.has('link_help'),'command/tool registration failed');
const ctx={hasUI:false,ui:{notify:(m)=>errors.push(m),setStatus:()=>{}},isIdle:()=>true,hasPendingMessages:()=>false};
try {
 for(const handler of ext.handlers.get('session_start')||[])await handler({},ctx);
 const call=async(args)=>{await command.handler(args,ctx);return messages.at(-1)?.message.content};
 assert((await call('')).includes('/link peers'),'help missing');
 assert((await call('peers'))==='[]','peer lookup failed');
 assert((await call(`send ${process.env.AGENT_LINK_ID} Hello peer`)).includes('Queued'),'send failed');
 const inbox=JSON.parse(await call('inbox'));assert(inbox[0].text==='Hello peer','inbox missing sent message');
 await call('ack '+inbox[0].id);
 assert((await call('inbox')).includes('No unacknowledged'),'ack did not clear inbox');
 assert(JSON.parse(await call('history')).some(m=>m.text==='Hello peer'),'history missing');
 assert((await call('tasks'))==='[]','tasks list failed');
 assert((await call('requests'))==='[]','requests list failed');
 const start=ext.handlers.get('before_agent_start')[0],guard=ext.handlers.get('agent_before_settle')[0];
 start({systemPromptOptions:{promptGuidelines:[]}},ctx);
 const askResult=await ext.tools.get('link_send').definition.execute('test',{to:process.env.AGENT_LINK_ID,text:'Return a draft',expectsReply:true});
 assert((await guard({entries:[],context:{contextMessages:[]}},ctx))?.continue,'unanswered request did not trigger recovery');
 const response=await ext.tools.get('link_send').definition.execute('test',{to:process.env.AGENT_LINK_ID,text:'Concrete draft'});
 assert(response.details.replyTo===askResult.details.id,'single pending request not automatically correlated');
 await ext.tools.get('link_ack').definition.execute('test',{id:askResult.details.id});
 assert(!(await guard({entries:[],context:{contextMessages:[]}},ctx))?.continue,'completed request kept triggering recovery');
 start({systemPromptOptions:{promptGuidelines:[]}},ctx);
 const boundary={entries:[],context:{contextMessages:[{role:'assistant',content:[{type:'text',text:'I will execute link_send now.'}]}]}};
 assert((await guard(boundary,ctx))?.continue,'unexecuted action promise was not caught');
 assert((await guard(boundary,ctx))?.continue,'second recovery missing');
 assert(!(await guard(boundary,ctx))?.continue,'recovery limit ignored');
 start({systemPromptOptions:{promptGuidelines:[]}},ctx);
 ext.handlers.get('tool_execution_end')[0]({toolName:'link_spawn',isError:true,result:{content:[{type:'text',text:'invalid name'}]}},ctx);
 const empty={entries:[],context:{contextMessages:[]}};
 assert((await guard(empty,ctx))?.continue,'failed tool was not recovered');
 ext.handlers.get('tool_execution_end')[0]({toolName:'link_spawn',isError:false},ctx);
 assert(!(await guard(empty,ctx))?.continue,'successful retry did not clear failure');
 await call('send');await call('spawn helper Research');await call('nonsense');
 assert(errors.length===3,'invalid command or disabled spawn not reported');
 assert(messages.every(m=>m.options.triggerTurn===false),'slash command unnecessarily triggered model');
 console.log('PASS: real Pi extension loading, slash help/peers/send/inbox/ack/history/tasks, input errors, spawn gating, bounded follow-through/error recovery, and no model turns for slash commands.');
} finally {for(const handler of ext.handlers.get('session_shutdown')||[])await handler({},ctx);}
