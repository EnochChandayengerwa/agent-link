import {spawn,spawnSync} from 'node:child_process';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,existsSync,realpathSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve,dirname,basename} from 'node:path';
const binary=resolve(process.argv[2]),home=mkdtempSync(join(tmpdir(),'link-launch-'));
const log=join(home,'harness.jsonl'),fake=join(home,'harness'),thread='01010101-0101-4101-8101-010101010101';
const env={...process.env,AGENT_LINK_HOME:home,AGENT_LINK_PI:fake,AGENT_LINK_CODEX_BIN:fake,AGENT_LINK_CLAUDE_BIN:fake,AGENT_LINK_COPILOT_BIN:fake,AGENT_LINK_PI_EXTENSION:join(home,'extension.ts'),LAUNCHER_TEST_LOG:log};
delete env.HC_TERMINAL_ID; delete env.AGENT_LINK_ID; delete env.AGENT_LINK_WORKSPACE;delete env.AGENT_LINK_SOCKET;
const ok=(v,m)=>{if(!v)throw Error(m)};
env.PATH=dirname(binary)+':'+env.PATH;
const run=(args)=>spawnSync(basename(binary),args,{env,encoding:'utf8',timeout:35000});
writeFileSync(join(home,'extension.ts'),'// fixture');
writeFileSync(fake,`#!/bin/sh\nexec '${process.execPath}' '${join(home,'fake.mjs')}' "$@"\n`,{mode:0o700});
writeFileSync(join(home,'fake.mjs'),`import fs from 'node:fs';import readline from 'node:readline';import {DatabaseSync} from 'node:sqlite';const args=process.argv.slice(2);const log=(data)=>fs.appendFileSync(process.env.LAUNCHER_TEST_LOG,JSON.stringify({...data,at:Date.now()})+'\\n');
if(args[0]==='app-server'){
 const rl=readline.createInterface({input:process.stdin});rl.on('line',line=>{const r=JSON.parse(line);if(r.method==='initialize')console.log(JSON.stringify({id:r.id,result:{}}));if(r.method==='thread/name/set'){log({kind:'name',params:r.params});console.log(JSON.stringify({id:r.id,result:{}}));}if(r.method==='thread/start'){log({kind:'thread',params:r.params});console.log(JSON.stringify({id:r.id,result:{thread:{id:'${thread}'}}}));}});
}else if(args[0]==='resume'){
 log({kind:'resume',args,id:process.env.AGENT_LINK_ID});
 const db=new DatabaseSync(process.env.AGENT_LINK_HOME+'/link.sqlite');db.prepare('INSERT INTO messages(id,from_id,to_id,text,created) VALUES(?,?,?,?,?)').run('launcher-message','fixture',process.env.AGENT_LINK_ID,'Wake up',Date.now());setTimeout(()=>{db.prepare('UPDATE agents SET session_id=?,status=? WHERE id=?').run('fake-ready','online',process.env.AGENT_LINK_ID);log({kind:'ready'});db.close()},350);
 setTimeout(()=>process.exit(0),3000);
}else if(args[0]==='queue'){log({kind:'queue',args,parent:process.ppid});console.log('Queued message fixture');}
else {log({kind:'pi',args,id:process.env.AGENT_LINK_ID,workspace:process.env.AGENT_LINK_WORKSPACE,bin:process.env.AGENT_LINK_BIN,spawn:process.env.AGENT_LINK_HERDR});}
`);
try{
 let r=run(['start','pi','--name','alice','--workspace','studio']);ok(r.status===0,r.stderr);
 ok(existsSync(join(home,'service.pid')),'service was not started');
 const pid=readFileSync(join(home,'service.pid'),'utf8');
 const first=JSON.parse(readFileSync(log,'utf8').trim());ok(first.id==='alice'&&first.workspace==='studio','identity/workspace missing');ok(first.bin===binary,'launcher did not resolve its PATH executable');ok(first.args.includes('--extension')&&first.args.includes('--model'),'Pi configuration missing');ok(first.spawn===undefined,'Herdr spawning enabled outside Herdr');
 const identityDB=new DatabaseSync(join(home,'link.sqlite'));
 ok(identityDB.prepare('SELECT workspace FROM agents WHERE id=?').get('alice')?.workspace==='studio','launcher did not reserve workspace identity');identityDB.close();
 r=run(['start','pi','--name','alice','--workspace','other-studio']);ok(r.status===0,r.stderr);
 const scoped=readFileSync(log,'utf8').trim().split('\n').map(JSON.parse).at(-1);ok(scoped.id!=='alice'&&scoped.workspace==='other-studio','launcher names collided across workspaces');
 r=run(['start','codex','--name','leader','--workspace','studio','--effort','low','--directory',home]);ok(r.status===0,r.stderr);
 ok(readFileSync(join(home,'service.pid'),'utf8')===pid,'shared service was replaced');
 const rows=readFileSync(log,'utf8').trim().split('\n').map(JSON.parse);
 const start=rows.find(r=>r.kind==='thread');ok(start.params.ephemeral===false,'thread not persistent');ok(realpathSync(start.params.cwd)===realpathSync(home),'working directory not applied to thread');ok(start.params.config.model_reasoning_effort==='low','Codex effort not applied to exact thread');
 const resume=rows.find(r=>r.kind==='resume');ok(resume.args[1]===thread,'resumed wrong thread');ok(resume.args.some(a=>a.includes('"AGENT_LINK_ID"="leader"')),'MCP identity configuration missing');ok(!resume.args.some(a=>a.includes('\\/')),'TOML path escaping invalid');
 const calls=rows.filter(r=>r.kind==='queue');const ready=rows.find(r=>r.kind==='ready');ok(ready&&calls.every(r=>r.at>=ready.at),'watcher queued before the interactive runtime was ready');ok(calls.every(r=>!r.args.includes('--resume')),'watcher launched a competing writer');ok(calls.length===1&&calls[0].args.includes(thread),'automatic watcher not attached to returned thread');
 let running=true;try{process.kill(calls[0].parent,0)}catch{running=false}ok(!running,'watcher survived launcher exit');
 for(const kind of ['claude','copilot']) {
   const flag=kind==='claude'?'--mcp-config':'--additional-mcp-config';
   r=run(['start',kind,'--name',kind+'-test','--workspace','studio','--model','test-model','--role','Introduce yourself','--resume','saved-session']);ok(r.status===0,r.stderr);
   const row=readFileSync(log,'utf8').trim().split('\n').map(JSON.parse).at(-1);
   const cfg=JSON.parse(row.args[row.args.indexOf(flag)+1]).mcpServers['agent-link'];
   ok(cfg.command===binary && cfg.args.join(' ')==='mcp serve','wrong MCP executable');
   ok(cfg.env.AGENT_LINK_ID===kind+'-test' && cfg.env.AGENT_LINK_WORKSPACE==='studio','wrong MCP identity');
   ok(cfg.type===(kind==='claude'?'stdio':'local'),'wrong MCP transport');
   ok(row.args.includes('test-model')&&row.args.includes('saved-session')&&row.args.includes('Introduce yourself'),'harness options lost');
   ok(!row.args.some(a=>a.includes('allow-all')||a.includes('dangerously')),'permission policies overridden');
   if(kind==='copilot')ok(cfg.tools.includes('*')&&row.args.includes('--interactive'),'Copilot configuration incomplete');
 }
 const legacyHome=join(home,'legacy');mkdirSync(legacyHome);
 const legacyScript=join(home,'legacy.mjs');writeFileSync(legacyScript,`import http from 'node:http';const s=http.createServer((q,r)=>{r.setHeader('content-type','application/json');r.end(JSON.stringify({ok:true,version:'0.7.0'}))});s.listen(process.argv[2],()=>console.log('ready'));`);
 const legacy=spawn(process.execPath,[legacyScript,join(legacyHome,'link.sock')],{stdio:['ignore','pipe','pipe']});
 try{
   await new Promise((resolve,reject)=>{legacy.stdout.once('data',resolve);legacy.once('error',reject)});
   writeFileSync(join(legacyHome,'service.pid'),String(legacy.pid));
   const refused=spawnSync(binary,['start','pi','--name','probe'],{env:{...env,AGENT_LINK_HOME:legacyHome},encoding:'utf8',timeout:10000});
   ok(refused.status!==0&&refused.stderr.includes('older Link service'),'unverified legacy service not refused');
   process.kill(legacy.pid,0);
 }finally{legacy.kill();await new Promise(resolve=>legacy.once('exit',resolve));}
 env.HERDR_APP_HOME=home;writeFileSync(join(home,'programs.json'),JSON.stringify({programs:{existing:{name:'keep me'}},other:true}));
 r=run(['herdr','install-launchers']);ok(r.status===0,r.stderr);const menu=JSON.parse(readFileSync(join(home,'programs.json'),'utf8'));ok(menu.programs.existing&&menu.other,'menu settings overwritten');ok(menu.programs['agent-link-codex'].run[2]==='codex','Codex menu entry missing');ok(menu.programs['agent-link-claude']&&menu.programs['agent-link-copilot'],'new harness menu entries missing');
 writeFileSync(join(home,'programs.json'),'[]');ok(run(['herdr','install-launchers']).status!==0,'invalid menu config accepted');
 console.log('PASS: launcher service startup/reuse, Pi/Claude/Copilot configuration, exact Codex thread binding, automatic watcher lifecycle, TOML quoting, and Herdr menu preservation.');
}finally{
 if(existsSync(join(home,'service.pid'))){try{process.kill(Number(readFileSync(join(home,'service.pid'),'utf8')),'SIGTERM')}catch{}}
 rmSync(home,{recursive:true,force:true});
}
