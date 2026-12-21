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
  const contract = `Link tools are agent functions, not shell commands: link_help, link_peers, link_send, link_inbox, link_ack, link_history, link_requests, link_tasks, and optional link_spawn.
Act on authorized reversible work now without asking the operator to say go again. Preserve harness permissions; ask only for a genuine blocker. Use actual tools rather than narrating intentions; verify their results. Correct recoverable tool errors within the current run.
Use link_send with expectsReply=true for questions/delegations needing a result. Reply with the exact original message UUID in replyTo, send your result or concrete blocker, then link_ack. Ordinary updates/greetings need no reply; do not create acknowledgement loops.
Spawn sequentially, at most two managed helpers per workspace. Include the meaningful brief in context and a concrete firstTask. Helpers have Link tools only; return drafts to the parent to save. Roles can evolve.
Choose useful next actions within the brief. Aim for an observable deliverable, finite critique/revision rounds, and a saved artifact when file tools are available. Before stopping, finish available work or identify the specific reply/blocker you await. Use link_requests to inspect outstanding requests.`;
  function register(tool) { tools.set(tool.name,tool); pi.registerTool(tool); }
  const help = `Agent Link · ${name} · workspace ${workspace}
/link peers — discover peers
/link send AGENT MESSAGE — send an update
/link ask AGENT MESSAGE — send a reply-required request
/link inbox — recover unacknowledged messages
/link ack MESSAGE_ID — mark a message handled after completing it
/link history — recent sent/received messages
/link tasks — list shared tasks
/link requests — outstanding requests and replies
/link spawn NAME ROLE — create a Gemma Pi helper in a Herdr pane (when enabled)
/link help — this reference
Agent tools: link_help, link_peers, link_send, link_inbox, link_ack, link_history, link_requests, link_tasks, and optional link_spawn.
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
        else if(action==='ack') { if(rest.length!==1)throw Error('Usage: /link ack MESSAGE_ID'); params={id:rest[0]}; }
        else if(action==='tasks'||action==='requests') params={action:'list'};
        else if(action==='spawn') { if(rest.length<2)throw Error('Usage: /link spawn NAME ROLE'); params={name:rest[0],role:rest.slice(1).join(' ')}; }
        else if(!['peers','inbox','history'].includes(action))throw Error('Unknown Link action. Use /link help.');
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
    try { if (!ctx.isIdle() || ctx.hasPendingMessages()) return; await api('/v1/recover','POST',{agent:id}); const fetched=await inbox(`&session=${encodeURIComponent(sessionId)}`); const messages=fetched.filter(m=>!autoDelivered.has(m.id)); if(messages.length) { try { pi.sendMessage({customType:'agent-link',content:`Agent Link inbox (${messages.length} message${messages.length===1?'':'s'}):\n`+messages.map(m=>`[id:${m.id}] from ${m.from}${m.taskId?` task ${m.taskId}`:''}${m.expectsReply?' REPLY REQUIRED: send result with replyTo set to this exact UUID before acknowledging':''}:\n${m.text}`).join('\n\n'),display:true},{triggerTurn:true}); for(const m of messages)autoDelivered.add(m.id); } catch(e) { await Promise.all(messages.map(m=>api('/v1/retry','POST',{agent:id,id:m.id}).catch(()=>{}))); throw e; } } }
    catch(e) { try { if(ctx?.hasUI)ctx.ui.setStatus('agent-link',`Link offline: ${e.message}`); } catch {} }
    finally { busy=false; }
  }
  pi.on('session_start',async(_e,c)=>{ctx=c;try{await api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId});ctx.ui.setStatus('agent-link',`Link · ${name} · /link`);pi.sendMessage({customType:'agent-link-startup',content:`Link ready: ${name} · ${workspace}\nAvailable agent tools: ${[...tools.keys()].join(', ')}. These are functions, not shell commands.\nType /link for the reference, /link peers to discover teammates, or /link ask AGENT REQUEST for a tracked request. Incoming messages wake this Pi session while idle. Helpers: two per workspace, subject to memory checks.`,display:true},{triggerTurn:false})}catch(e){ctx.ui.notify(`Agent Link: ${e.message}`,'error')};poll=setInterval(()=>{if(!ctx)return;void api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId}).catch(()=>{});try {void beat(ctx.isIdle()?'online':'working').catch(()=>{})}catch{};void deliver()},5000);poll.unref?.()});
  pi.on('agent_settled',(_e,c)=>{ctx=c;clearTimeout(settleTimer);settleTimer=setTimeout(()=>void deliver(),100);settleTimer.unref?.()});
  pi.on('session_shutdown',()=>{clearInterval(poll);clearTimeout(settleTimer);ctx=undefined});
  pi.on('before_agent_start',event=>{
    recoveryAttempts=0;failedTools.clear();actedThisRun=false;
    event.systemPromptOptions.promptGuidelines.push(`Identity: ${name} (${id}), workspace ${workspace}. ${contract}`);
  });
  pi.on('tool_execution_end',event=>{
    if(event.isError&&event.toolName.startsWith('link_')) failedTools.set(event.toolName,JSON.stringify(event.result?.content||event.result||'failed').slice(0,1200));
    else { failedTools.delete(event.toolName); if(['link_send','link_spawn'].includes(event.toolName))actedThisRun=true; }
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
    const reason=pending.length?`Reply-required messages remain: ${pending.map(m=>`${m.id} from ${m.from}`).join(', ')}. Send a substantive result or concrete blocker with replyTo, then acknowledge.`:failedTools.size?`Fix these failed tools and retry the needed action: ${JSON.stringify([...failedTools])}`:firstContribution?`Your first concrete contribution is still due. Send it to ${process.env.AGENT_LINK_PARENT}, or ask that parent for missing brief information with expectsReply=true.`:'You described a Link action without a successful send. Execute the required tool now, or report a concrete blocker.';
    return {entries:[...event.entries,{type:'custom_message',customType:'agent-link-recovery',content:`Link follow-through check (${recoveryAttempts}/2). ${reason} Do not ask the operator to say go for already-authorized work.`,display:true}],continue:true};
  });
  if (process.env.AGENT_LINK_HERDR === '1') {
    register({name:'link_spawn',label:'Link spawn helper',description:'Create a persistent Pi helper in a new pane beside this Herdr session. Two managed helpers per workspace, with memory admission checks. Reuse an existing name to avoid duplicates. Helpers cannot spawn helpers.',parameters:Type.Object({name:Type.String({pattern:'^[a-z][a-z0-9_-]{0,31}$'}),role:Type.String({minLength:1,maxLength:2000}),context:Type.Optional(Type.String({maxLength:2000})),firstTask:Type.Optional(Type.String({maxLength:2000})),model:Type.Optional(Type.Union([Type.Literal('gemma'),Type.Literal('inkling')])),placement:Type.Optional(Type.Union([Type.Literal('right'),Type.Literal('down')]))}),async execute(_call,p){
      const launch=()=>new Promise((resolve,reject)=>{
        const child=execFile('/usr/bin/env',[process.env.AGENT_LINK_BIN||'agent-link','herdr','spawn'],{env:{...process.env,AGENT_LINK_ID:id,AGENT_LINK_WORKSPACE:workspace},timeout:90000,maxBuffer:64000},(error,stdout,stderr)=>{if(error)reject(Error(stderr.trim()||error.message));else {try{resolve(JSON.parse(stdout))}catch(e){reject(e)}}});
        child.stdin.end(JSON.stringify(p));
      });
      const queued=spawnQueue.then(launch,launch);spawnQueue=queued.catch(()=>{});
      const result=await queued;
      return {content:[{type:'text',text:JSON.stringify(result)}],details:result};
    }});
  }
  register({name:'link_peers',label:'Agent Link peers',description:'Discover online agent sessions in this workspace.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/agents?workspace=${encodeURIComponent(workspace)}`);return {content:[{type:'text',text:JSON.stringify(r.agents.filter(a=>a.id!==id))}]}}});
  register({name:'link_send',label:'Agent Link send',description:'Send a durable freeform message. Set expectsReply=true for questions/delegation. Reply with the original UUID in replyTo before acknowledging. Optional thread, reply, context references, and task metadata can connect it to other work.',parameters:Type.Object({to:Type.String(),text:Type.String({minLength:1,maxLength:8000}),taskId:Type.Optional(Type.String()),threadId:Type.Optional(Type.String()),replyTo:Type.Optional(Type.String({description:'Exact ID of the incoming message you are replying to, not its replyTo field'})),contextRefs:Type.Optional(Type.Array(Type.String())),idempotencyKey:Type.Optional(Type.String()),expectsReply:Type.Optional(Type.Boolean({description:'True for a question/new assignment needing a reply; false/omit for results and FYI updates'})),replyTimeoutSeconds:Type.Optional(Type.Integer({minimum:30,maximum:3600}))}),async execute(_id,p){
    let replyTo=p.replyTo;
    if(!replyTo){const candidates=(await inbox('&recover=1')).filter(m=>m.from===p.to&&m.expectsReply);if(candidates.length===1)replyTo=candidates[0].id;}
    const r=await api('/v1/send','POST',{from:id,to:p.to,text:p.text,taskId:p.taskId,threadId:p.threadId,replyTo,expectsReply:p.expectsReply,replyTimeoutSeconds:p.replyTimeoutSeconds,contextRefs:p.contextRefs,idempotencyKey:p.idempotencyKey});if(p.to===process.env.AGENT_LINK_PARENT)firstContribution=false;actedThisRun=true;return {content:[{type:'text',text:`Queued ${r.message.id} to ${p.to}; delivery is tracked separately from completion.`}],details:r.message}}});
  register({name:'link_inbox',label:'Agent Link inbox',description:'Read unacknowledged messages addressed to this agent, including messages already presented in the current turn.',parameters:Type.Object({}),async execute(){const ms=await inbox('&recover=1');return {content:[{type:'text',text:ms.length?JSON.stringify(ms):'No unacknowledged messages.'}],details:{count:ms.length}}}});
  register({name:'link_ack',label:'Agent Link acknowledge',description:'Mark a received message handled after acting on it.',parameters:Type.Object({id:Type.String()}),async execute(_id,p){const r=await api('/v1/ack','POST',{agent:id,sessionId,id:p.id});return {content:[{type:'text',text:`Acknowledged ${r.id}.`}]}}});
  register({name:'link_requests',label:'Link requests',description:'List outgoing requests expecting replies, or cancel one. Status shows waiting/answered/overdue/stalled independently of acknowledgement.',parameters:Type.Object({action:Type.Optional(Type.Union([Type.Literal('list'),Type.Literal('cancel')])),id:Type.Optional(Type.String())}),async execute(_id,p){const r=p.action==='cancel'?await api('/v1/requests/cancel','POST',{agent:id,id:p.id}):await api(`/v1/requests?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.requests||r)}]}}});
  register({name:'link_history',label:'Agent Link history',description:'Review recent messages sent or received by this agent.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/history?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.messages)}]}}});
  register({name:'link_tasks',label:'Agent Link tasks',description:'Create/list tasks, claim a task, update task status, or add a progress note.',parameters:Type.Object({action:Type.Union([Type.Literal('list'),Type.Literal('create'),Type.Literal('claim'),Type.Literal('update'),Type.Literal('note')]),taskId:Type.Optional(Type.String()),title:Type.Optional(Type.String()),description:Type.Optional(Type.String()),assignee:Type.Optional(Type.String()),status:Type.Optional(Type.Union([Type.Literal('open'),Type.Literal('claimed'),Type.Literal('blocked'),Type.Literal('done'),Type.Literal('cancelled')])),note:Type.Optional(Type.String())}),async execute(_id,p){if(p.action==='create'){const r=await api('/v1/tasks','POST',{agent:id,title:p.title,description:p.description,assignee:p.assignee});return {content:[{type:'text',text:JSON.stringify(r.task)}]}}if(p.action==='list')return {content:[{type:'text',text:JSON.stringify((await api(`/v1/tasks?agent=${encodeURIComponent(id)}`)).tasks)}]};if(!p.taskId)return {content:[{type:'text',text:'taskId is required'}],isError:true};const data=p.action==='claim'?{assignee:id,status:'claimed',agent:id,note:p.note||`Claimed by ${name}`} : p.action==='note'?{agent:id,note:p.note}: {agent:id,assignee:p.assignee,status:p.status,note:p.note};const r=await api(`/v1/tasks/${encodeURIComponent(p.taskId)}`,'POST',data);return {content:[{type:'text',text:JSON.stringify(r.task)}]}}});
}
