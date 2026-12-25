import { Type } from 'typebox';
import http from 'node:http';
import path from 'node:path';
import os from 'node:os';
import { randomUUID } from 'node:crypto';
import { execFile } from 'node:child_process';

export default function(pi) {
  const socket = process.env.AGENT_LINK_SOCKET || path.join(os.homedir(), '.agent-link', 'link.sock');
  const id = process.env.AGENT_LINK_ID || `pi-${process.pid}`;
  const name = process.env.AGENT_LINK_NAME || id;
  const workspace = process.env.AGENT_LINK_WORKSPACE || 'default';
  const sessionId = randomUUID();
  let ctx, poll, settleTimer, busy=false;
  // Keep automatic delivery at-most-once per Pi process. The server retains
  // unacknowledged messages for explicit recovery, but a long generation must
  // not receive the same prompt again when its delivery lease expires.
  const autoDelivered = new Set();
  const tools = new Map();
  let recoveryAttempts=0, failedTools=new Map(), firstContribution=Boolean(process.env.AGENT_LINK_PARENT), actedThisRun=false;
  let spawnQueue=Promise.resolve();
  const contract = `Tools: link_help, link_status, link_peers, link_send, link_reply, link_inbox, link_ack, link_history, link_requests, link_runs, link_artifacts, link_tasks; link_spawn when Herdr-enabled. Use actual tool calls instead of narrating future ones.
Your runtime ID is immutable; a role/title never makes you another peer. Use link_status when unsure. Link tools are functions, not shell commands. @mentions do not deliver messages.
Act now on authorized reversible work. Failed tool calls are NOT queued or executed: correct the arguments, inspect link_status, reassign a missing role, or do the work yourself. Never wait for a nonexistent peer or an unsuccessful send.
For results, prefer link_reply {id,text}: it derives the recipient, handles reminders, and acknowledges after storing the reply. Do not request a reply to a result/FYI. Use link_send {to,text,expectsReply:true} for new questions or delegated work. Use actual IDs from tool results/peers.
Spawning has no fixed count ceiling and accepts mixed case/spaces in names. Memory admission still applies. Pi collaborators have Link tools; Codex collaborators have their normal files/research tools and automatic wake-up. Spawn only for concrete useful work, reuse peers, and return actual contributions rather than greeting or forwarding assignments.
Keep updates brief. Choose provisional assumptions when safe, finish an observable deliverable, and have a file-capable peer save it. Do not ask the operator to say go again; preserve harness permissions. Stop only at completion or a concrete blocker/dependency.`
  function register(tool) { tools.set(tool.name,tool); pi.registerTool(tool); }
  const help = `Agent Link · ${name} · workspace ${workspace}
/link status — identity, roles, peers, and outstanding work
/link peers — discover peers
/link send AGENT MESSAGE — send an update
/link ask AGENT MESSAGE — send a reply-required request
/link inbox — recover unacknowledged messages
/link reply MESSAGE_ID RESULT — reply and acknowledge atomically
/link cancel MESSAGE_ID — cancel your outgoing request
/link ack MESSAGE_ID — mark a message handled after completing it
/link history — recent sent/received messages
/link runs — inspect collaborative runs
/link tasks — list shared tasks
/link requests — outstanding requests and replies
/link spawn [pi|codex] NAME ROLE — create a collaborator
/link spawn {JSON} — full spawn options, including mixed-case names with spaces
/link retire AGENT_ID — close self or your managed collaborator
/link help — this reference
Agent tools: link_help, link_status, link_peers, link_reply, link_send, link_inbox, link_ack, link_history, link_requests, link_runs, link_artifacts, link_tasks, and optional link_spawn.
Ask the agent to use link_tasks for task creation/updates or link_spawn for model/placement options.
Tools are agent functions, not shell commands. Replies use link_send; no fixed request format is required.`;
  register({name:'link_help',label:'Agent Link help',description:'Show Agent Link tools, identity, and Pi slash-command reference.',parameters:Type.Object({}),async execute(){return {content:[{type:'text',text:help+'\n'+contract}]}}});
  pi.registerCommand('link', {
    description:'Link help, peers, send, inbox, ack, history, requests, tasks, or spawn',
    handler:async(args,c)=>{
      try {
        const [action='help',...rest] = args.trim().split(/\s+/).filter(Boolean);
        let params={}, tool='link_'+action;
        if(action==='help') { /* no arguments */ }
        else if(action==='send'||action==='ask') { if(rest.length<2)throw Error('Usage: /link send AGENT MESSAGE'); params={to:rest[0],text:rest.slice(1).join(' '),expectsReply:action==='ask'}; tool='link_send'; }
        else if(action==='reply') {if(rest.length<2)throw Error('Usage: /link reply MESSAGE_ID RESULT');params={id:rest[0],text:rest.slice(1).join(' ')};}
        else if(action==='retire') {if(rest.length!==1)throw Error('Usage: /link retire AGENT_ID');params={id:rest[0]};}
        else if(action==='cancel') {if(rest.length!==1)throw Error('Usage: /link cancel MESSAGE_ID');tool='link_requests';params={action:'cancel',id:rest[0]};}
        else if(action==='ack') { if(rest.length!==1)throw Error('Usage: /link ack MESSAGE_ID'); params={id:rest[0]}; }
        else if(action==='tasks'||action==='requests') params={action:'list'};
        else if(action==='spawn') {
          const tail=args.trim().slice('spawn'.length).trim();
          if(tail.startsWith('{'))params=JSON.parse(tail);
          else { const parts=[...rest]; const harness=['pi','codex'].includes(parts[0])?parts.shift():'pi';if(parts.length<2)throw Error('Usage: /link spawn [pi|codex] NAME ROLE, or /link spawn {JSON}');params={harness,name:parts[0],role:parts.slice(1).join(' ')}; }
        }
        else if(!['status','peers','inbox','history'].includes(action))throw Error('Unknown Link action. Use /link help.');
        if(!tools.has(tool))throw Error('Helper spawning is available only when launched through Link in Herdr.');
        const result=await tools.get(tool).execute('slash-'+randomUUID(),params);
        pi.sendMessage({customType:'agent-link-command',content:result.content.filter(x=>x.type==='text').map(x=>x.text).join('\n'),display:true},{triggerTurn:false});
      } catch(e) { c.ui.notify(`Agent Link: ${e.message}`,'error'); }
    }
  });
  async function api(route, method='GET', data) {
    const payload=data?JSON.stringify(data):''; const result=await new Promise((resolve,reject)=>{const req=http.request({socketPath:socket,path:route,method,headers:{'content-type':'application/json','content-length':Buffer.byteLength(payload)}},res=>{let raw='';res.setEncoding('utf8');res.on('data',c=>raw+=c);res.on('end',()=>{try{resolve({status:res.statusCode,data:JSON.parse(raw)})}catch(e){reject(e)}})});req.setTimeout(5000,()=>req.destroy(Error('Link request timed out')));req.on('error',reject);if(payload)req.write(payload);req.end()});if(result.status<200||result.status>=300)throw Error(result.data.error||`Agent Link ${result.status}`);return result.data;
  }
  async function inbox(options='') { return (await api(`/v1/inbox?agent=${encodeURIComponent(id)}${options}`)).messages; }
  async function beat(status='online') { await api('/v1/status','POST',{id,sessionId,status}); }
  async function deliver() {
    if (!ctx || busy) return;
    busy=true;
    try { if (!ctx.isIdle() || ctx.hasPendingMessages()) return; await api('/v1/recover','POST',{agent:id}); const fetched=await inbox(`&session=${encodeURIComponent(sessionId)}&limit=2`); const messages=fetched.filter(m=>!autoDelivered.has(m.id)); if(messages.length) { try { pi.sendMessage({customType:'agent-link',content:`YOU are ${id}; these are separate peers or labelled service reports. Failed sends are not queued. Agent Link inbox (${messages.length} message${messages.length===1?'':'s'}):\n`+messages.map(m=>`[id:${m.id}] from ${m.from}${m.requestId?` original request:${m.requestId}`:''}${m.taskId?` task ${m.taskId}`:''}${m.expectsReply?' REPLY REQUIRED: use link_reply with this message ID and your actual result':''}:\n${m.text}`).join('\n\n'),display:true},{triggerTurn:true}); for(const m of messages)autoDelivered.add(m.id); } catch(e) { await Promise.all(messages.map(m=>api('/v1/retry','POST',{agent:id,id:m.id}).catch(()=>{}))); throw e; } } }
    catch(e) { try { if(ctx?.hasUI)ctx.ui.setStatus('agent-link',`Link offline: ${e.message}`); } catch {} }
    finally { busy=false; }
  }
  pi.on('session_start',async(_e,c)=>{ctx=c;try{await api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId,role:process.env.AGENT_LINK_ROLE||'',capabilities:['link','reply-tool-v1',...(process.env.AGENT_LINK_HERDR==='1'?['spawn:pi','spawn:codex']:[])]});ctx.ui.setStatus('agent-link',`Link · ${name} · /link`);pi.sendMessage({customType:'agent-link-startup',content:`Link ready: ${name} · ${workspace}\nAvailable agent tools: ${[...tools.keys()].join(', ')}. These are functions, not shell commands.\nType /link for the reference, /link peers to discover teammates, or /link ask AGENT REQUEST for a tracked request. Incoming messages wake this Pi session while idle. No fixed helper-count limit; memory admission applies. Use link_reply for results. Names accept mixed case/spaces. Pi helpers have Link tools; spawn harness=codex for files/research.`,display:true},{triggerTurn:false})}catch(e){ctx.ui.notify(`Agent Link: ${e.message}`,'error')};poll=setInterval(()=>{if(!ctx)return;void api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId,role:process.env.AGENT_LINK_ROLE||'',capabilities:['link','reply-tool-v1',...(process.env.AGENT_LINK_HERDR==='1'?['spawn:pi','spawn:codex']:[])]}).catch(()=>{});try {void beat(ctx.isIdle()?'online':'working').catch(()=>{})}catch{};void deliver()},5000);poll.unref?.()});
  pi.on('agent_settled',(_e,c)=>{ctx=c;clearTimeout(settleTimer);settleTimer=setTimeout(()=>void deliver(),100);settleTimer.unref?.()});
  pi.on('session_shutdown',()=>{clearInterval(poll);clearTimeout(settleTimer);ctx=undefined});
  pi.on('before_agent_start',event=>{
    recoveryAttempts=0;failedTools.clear();actedThisRun=false;
    event.systemPromptOptions.promptGuidelines.push(`Identity: ${name} (${id}), workspace ${workspace}. ${contract}`);
  });
  pi.on('tool_execution_end',event=>{
    if(event.isError&&event.toolName.startsWith('link_')) failedTools.set(event.toolName,JSON.stringify(event.result?.content||event.result||'failed').slice(0,1200));
    else { failedTools.delete(event.toolName); if(['link_send','link_reply','link_spawn'].includes(event.toolName))actedThisRun=true; }
  });
  pi.on('agent_before_settle',async(event,c)=>{
    let pending=[];
    try { pending=(await inbox('&recover=1')).filter(m=>m.expectsReply); } catch { /* transport errors are reported by tool/polling paths */ }
    const last=(event.context?.contextMessages||[]).filter(m=>m.role==='assistant').at(-1);
    const prose=(Array.isArray(last?.content)?last.content:[]).filter(b=>b.type==='text').map(b=>b.text).join(' ');
    const promised=!actedThisRun && /(?:I will|I am (?:now |ready to )?|executing|preparing to)[\s\S]{0,100}link_(?:send|spawn)/i.test(prose);
    if(!pending.length&&!firstContribution&&!failedTools.size&&!promised)return;
    if(recoveryAttempts>=2){
      try { if(c.hasUI)c.ui.setStatus('agent-link',`Link stalled · /link inbox · /link requests`); } catch {}
      return;
    }
    recoveryAttempts++;
    const reason=pending.length?`Reply-required messages remain: ${pending.map(m=>`${m.id} from ${m.from}`).join(', ')}. Use link_reply with the incoming ID and a substantive result or concrete blocker. Your actual runtime ID is ${id}; do not adopt the sender identity.`:failedTools.size?`Failed calls did NOT execute. Use link_status to inspect real peers; fix the arguments, spawn/reassign the missing role, or do the work yourself. Do not merely wait. Errors: ${JSON.stringify([...failedTools])}`:firstContribution?`Your first concrete contribution is still due. Use link_reply on your initial incoming assignment to return it, or ask that parent for missing brief information with expectsReply=true.`:'You described a Link action without a successful send. Execute the required tool now, or report a concrete blocker.';
    return {entries:[...event.entries,{type:'custom_message',customType:'agent-link-recovery',content:`Link follow-through check (${recoveryAttempts}/2). ${reason} Do not ask the operator to say go for already-authorized work.`,display:true}],continue:true};
  });
  if (process.env.AGENT_LINK_HERDR === '1') {
    register({name:'link_retire',label:'Link retire',description:'Close a managed collaborator after delivering results. Only itself or its creator can retire it; retains history. Do not retire unrelated peers.',parameters:Type.Object({id:Type.String()}),async execute(_call,p){const r=await new Promise((resolve,reject)=>{const child=execFile('/usr/bin/env',[process.env.AGENT_LINK_BIN||'agent-link','herdr','retire'],{env:{...process.env,AGENT_LINK_ID:id,AGENT_LINK_WORKSPACE:workspace},timeout:30000},(e,out,err)=>e?reject(Error(err||e.message)):resolve(JSON.parse(out)));child.stdin.end(JSON.stringify(p))});return {content:[{type:'text',text:JSON.stringify(r)}]}}});
    register({name:'link_spawn',label:'Link spawn helper',description:'Create/reuse a collaborator in Herdr. Mixed-case names/spaces are accepted; returned id is authoritative. No fixed count limit; memory admission applies. Give real context and an actionable firstTask. harness=pi (default) uses gemma/inkling with Link tools. harness=codex enables normal files/research, low effort by default, and automatic wake-up. Helpers can spawn. Reuse peers before spawning.',parameters:Type.Object({name:Type.String({minLength:1,maxLength:80}),role:Type.String({minLength:1,maxLength:2000}),context:Type.Optional(Type.String({maxLength:5500})),firstTask:Type.Optional(Type.String({maxLength:2000})),harness:Type.Optional(Type.Union([Type.Literal('pi'),Type.Literal('codex')])),model:Type.Optional(Type.String({maxLength:100})),effort:Type.Optional(Type.Union([Type.Literal('low'),Type.Literal('medium'),Type.Literal('high')])),directory:Type.Optional(Type.String()),placement:Type.Optional(Type.Union([Type.Literal('right'),Type.Literal('down')]))}),async execute(_call,p){
      const launch=()=>new Promise((resolve,reject)=>{
        const child=execFile('/usr/bin/env',[process.env.AGENT_LINK_BIN||'agent-link','herdr','spawn'],{env:{...process.env,AGENT_LINK_ID:id,AGENT_LINK_WORKSPACE:workspace},timeout:90000,maxBuffer:64000},(error,stdout,stderr)=>{if(error)reject(Error(stderr.trim()||error.message));else {try{resolve(JSON.parse(stdout))}catch(e){reject(e)}}});
        child.stdin.end(JSON.stringify(p));
      });
      const queued=spawnQueue.then(launch,launch);spawnQueue=queued.catch(()=>{});
      const result=await queued;
      return {content:[{type:'text',text:JSON.stringify(result)}],details:result};
    }});
  }
  register({name:'link_status',label:'Link status',description:'Inspect your immutable identity, roles, real peers, incoming messages, and outstanding requests. Use when stuck or after errors.',parameters:Type.Object({}),async execute(){return {content:[{type:'text',text:JSON.stringify(await api(`/v1/status?agent=${encodeURIComponent(id)}`))}]}}});
  register({name:'link_reply',label:'Link reply',description:'Return a result or concrete blocker by incoming message/reminder ID. Infers recipient, correlates the original request, deduplicates exact retries, and acknowledges only after storing the reply. No reply required to a result.',parameters:Type.Object({id:Type.String(),text:Type.String({minLength:1,maxLength:8000})}),async execute(_call,p){const r=await api('/v1/reply','POST',{agent:id,sessionId,...p});actedThisRun=true;if(r.message.to===process.env.AGENT_LINK_PARENT)firstContribution=false;return {content:[{type:'text',text:`Stored reply ${r.message.id}; acknowledged ${r.acknowledged}.`}],details:r.message}}});
  register({name:'link_peers',label:'Agent Link peers',description:'Discover online agent sessions in this workspace.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/agents?workspace=${encodeURIComponent(workspace)}`);return {content:[{type:'text',text:JSON.stringify(r.agents.filter(a=>a.id!==id))}]}}});
  register({name:'link_send',label:'Agent Link send',description:'Send a durable freeform message. Set expectsReply=true for questions/delegation. Reply with the original UUID in replyTo before acknowledging. Optional thread, reply, context references, and task metadata can connect it to other work.',parameters:Type.Object({to:Type.Optional(Type.String()),text:Type.String({minLength:1,maxLength:8000}),taskId:Type.Optional(Type.String()),threadId:Type.Optional(Type.String()),replyTo:Type.Optional(Type.String({description:'Exact ID of the incoming message you are replying to, not its replyTo field'})),contextRefs:Type.Optional(Type.Array(Type.String())),idempotencyKey:Type.Optional(Type.String()),expectsReply:Type.Optional(Type.Boolean({description:'True for a question/new assignment needing a reply; false/omit for results and FYI updates'})),replyTimeoutSeconds:Type.Optional(Type.Integer({minimum:30,maximum:3600}))}),async execute(_id,p){
    const replyTo=p.replyTo;
    const r=await api('/v1/send','POST',{from:id,to:p.to,text:p.text,taskId:p.taskId,threadId:p.threadId,replyTo,expectsReply:p.expectsReply,replyTimeoutSeconds:p.replyTimeoutSeconds,contextRefs:p.contextRefs,idempotencyKey:p.idempotencyKey});if(p.to===process.env.AGENT_LINK_PARENT)firstContribution=false;actedThisRun=true;return {content:[{type:'text',text:`Queued ${r.message.id} to ${p.to}; delivery is tracked separately from completion.`}],details:r.message}}});
  register({name:'link_inbox',label:'Agent Link inbox',description:'Read unacknowledged messages addressed to this agent, including messages already presented in the current turn.',parameters:Type.Object({}),async execute(){const ms=await inbox('&recover=1');return {content:[{type:'text',text:ms.length?JSON.stringify(ms):'No unacknowledged messages.'}],details:{count:ms.length}}}});
  register({name:'link_ack',label:'Agent Link acknowledge',description:'Mark a received message handled after acting on it.',parameters:Type.Object({id:Type.String()}),async execute(_id,p){const r=await api('/v1/ack','POST',{agent:id,sessionId,id:p.id});return {content:[{type:'text',text:`Acknowledged ${r.id}.`}]}}});
  register({name:'link_requests',label:'Link requests',description:'List outgoing requests expecting replies, or cancel one. Status shows waiting/answered/overdue/stalled independently of acknowledgement.',parameters:Type.Object({action:Type.Optional(Type.Union([Type.Literal('list'),Type.Literal('cancel')])),id:Type.Optional(Type.String())}),async execute(_id,p){const r=p.action==='cancel'?await api('/v1/requests/cancel','POST',{agent:id,id:p.id}):await api(`/v1/requests?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.requests||r)}]}}});
  register({name:'link_history',label:'Agent Link history',description:'Review recent messages sent or received by this agent.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/history?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.messages)}]}}});
  register({name:'link_runs',label:'Agent Link runs',description:'Create or inspect a durable collaborative run.',parameters:Type.Object({action:Type.Union([Type.Literal('list'),Type.Literal('create'),Type.Literal('get')]),runId:Type.Optional(Type.String()),objective:Type.Optional(Type.String())}),async execute(_id,p){if(p.action==='create'){const r=await api('/v1/runs','POST',{agent:id,objective:p.objective});return {content:[{type:'text',text:JSON.stringify(r.run)}]}}if(p.action==='get'){const r=await api(`/v1/runs/${encodeURIComponent(p.runId||'')}?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.run)}]}}const r=await api(`/v1/runs?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.runs)}]}}});
  register({name:'link_tasks',label:'Agent Link tasks',description:'Create/list tasks, claim a task, update task status, or add a progress note.',parameters:Type.Object({action:Type.Union([Type.Literal('list'),Type.Literal('create'),Type.Literal('claim'),Type.Literal('update'),Type.Literal('note')]),taskId:Type.Optional(Type.String()),runId:Type.Optional(Type.String()),dependsOn:Type.Optional(Type.Array(Type.String())),title:Type.Optional(Type.String()),description:Type.Optional(Type.String()),assignee:Type.Optional(Type.String()),status:Type.Optional(Type.Union([Type.Literal('open'),Type.Literal('claimed'),Type.Literal('blocked'),Type.Literal('done'),Type.Literal('cancelled')])),note:Type.Optional(Type.String())}),async execute(_id,p){if(p.action==='create'){const r=await api('/v1/tasks','POST',{agent:id,title:p.title,description:p.description,assignee:p.assignee,runId:p.runId,dependsOn:p.dependsOn});return {content:[{type:'text',text:JSON.stringify(r.task)}]}}if(p.action==='list')return {content:[{type:'text',text:JSON.stringify((await api(`/v1/tasks?agent=${encodeURIComponent(id)}${p.runId?`&runId=${encodeURIComponent(p.runId)}`:''}`)).tasks)}]};if(!p.taskId)return {content:[{type:'text',text:'taskId is required'}],isError:true};const data=p.action==='claim'?{assignee:id,status:'claimed',agent:id,note:p.note||`Claimed by ${name}`} : p.action==='note'?{agent:id,note:p.note}: {agent:id,assignee:p.assignee,status:p.status,note:p.note,runId:p.runId,dependsOn:p.dependsOn};const r=await api(`/v1/tasks/${encodeURIComponent(p.taskId)}`,'POST',data);return {content:[{type:'text',text:JSON.stringify(r.task)}]}}});
}
