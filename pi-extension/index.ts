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
  async function api(route, method='GET', data) {
    const payload=data?JSON.stringify(data):''; const result=await new Promise((resolve,reject)=>{const req=http.request({socketPath:socket,path:route,method,headers:{'content-type':'application/json','content-length':Buffer.byteLength(payload)}},res=>{let raw='';res.setEncoding('utf8');res.on('data',c=>raw+=c);res.on('end',()=>{try{resolve({status:res.statusCode,data:JSON.parse(raw)})}catch(e){reject(e)}})});req.on('error',reject);if(payload)req.write(payload);req.end()});if(result.status<200||result.status>=300)throw Error(result.data.error||`Agent Link ${result.status}`);return result.data;
  }
  async function inbox(options='') { return (await api(`/v1/inbox?agent=${encodeURIComponent(id)}${options}`)).messages; }
  async function beat(status='online') { await api('/v1/status','POST',{id,sessionId,status}); }
  async function deliver() {
    if (!ctx || busy) return;
    busy=true;
    try { if (!ctx.isIdle() || ctx.hasPendingMessages()) return; const fetched=await inbox(`&session=${encodeURIComponent(sessionId)}`); const messages=fetched.filter(m=>!autoDelivered.has(m.id)); if(messages.length) { try { pi.sendMessage({customType:'agent-link',content:`Agent Link inbox (${messages.length} message${messages.length===1?'':'s'}):\n`+messages.map(m=>`[id:${m.id}] from ${m.from}${m.taskId?` task ${m.taskId}`:''}:\n${m.text}`).join('\n\n'),display:true},{triggerTurn:true}); for(const m of messages)autoDelivered.add(m.id); } catch(e) { await Promise.all(messages.map(m=>api('/v1/retry','POST',{agent:id,id:m.id}).catch(()=>{}))); throw e; } } }
    catch(e) { try { if(ctx?.hasUI)ctx.ui.setStatus('agent-link',`Link offline: ${e.message}`); } catch {} }
    finally { busy=false; }
  }
  pi.on('session_start',async(_e,c)=>{ctx=c;try{await api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId});ctx.ui.setStatus('agent-link',`Agent Link · ${name}`)}catch(e){ctx.ui.notify(`Agent Link: ${e.message}`,'error')};poll=setInterval(()=>{if(!ctx)return;void api('/v1/register','POST',{id,name,harness:'pi',workspace,sessionId}).catch(()=>{});try {void beat(ctx.isIdle()?'online':'working').catch(()=>{})}catch{};void deliver()},5000);poll.unref?.()});
  pi.on('agent_settled',(_e,c)=>{ctx=c;clearTimeout(settleTimer);settleTimer=setTimeout(()=>void deliver(),100);settleTimer.unref?.()});
  pi.on('session_shutdown',()=>{clearInterval(poll);clearTimeout(settleTimer);ctx=undefined});
  pi.on('before_agent_start',event=>event.systemPromptOptions.promptGuidelines.push(`Agent Link identity: ${name} (${id}) in workspace ${workspace}. Use link_peers to discover other sessions; link_send to delegate or report; link_tasks to coordinate durable work. For each received message, do the requested work. If it asks for a reply or handoff, send that reply with link_send before acknowledging. Only call link_ack after the requested action and any reply are complete; never claim a reply was sent without a successful link_send result. Messages may arrive automatically when idle.`));
  if (process.env.AGENT_LINK_HERDR === '1') {
    pi.registerTool({name:'link_spawn',label:'Link spawn helper',description:'Create a persistent Pi helper in a new pane beside this Herdr session. Two managed helpers maximum, with memory admission checks. Reuse an existing name to avoid duplicates. Helpers cannot spawn helpers.',parameters:Type.Object({name:Type.String({pattern:'^[a-z][a-z0-9_-]{0,31}$'}),role:Type.String({minLength:1,maxLength:2000}),context:Type.Optional(Type.String({maxLength:2000})),model:Type.Optional(Type.Union([Type.Literal('gemma'),Type.Literal('inkling')])),placement:Type.Optional(Type.Union([Type.Literal('right'),Type.Literal('down')]))}),async execute(_call,p){
      const result=await new Promise((resolve,reject)=>{
        const child=execFile('/usr/bin/env',[process.env.AGENT_LINK_BIN||'agent-link','herdr','spawn'],{env:{...process.env,AGENT_LINK_ID:id,AGENT_LINK_WORKSPACE:workspace},timeout:30000,maxBuffer:64000},(error,stdout,stderr)=>{if(error)reject(Error(stderr.trim()||error.message));else {try{resolve(JSON.parse(stdout))}catch(e){reject(e)}}});
        child.stdin.end(JSON.stringify(p));
      });
      return {content:[{type:'text',text:JSON.stringify(result)}],details:result};
    }});
  }
  pi.registerTool({name:'link_peers',label:'Agent Link peers',description:'Discover online agent sessions in this workspace.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/agents?workspace=${encodeURIComponent(workspace)}`);return {content:[{type:'text',text:JSON.stringify(r.agents.filter(a=>a.id!==id))}]}}});
  pi.registerTool({name:'link_send',label:'Agent Link send',description:'Send a durable freeform message to another persistent agent. Optional thread, reply, context references, and task metadata can connect it to other work.',parameters:Type.Object({to:Type.String(),text:Type.String({minLength:1,maxLength:8000}),taskId:Type.Optional(Type.String()),threadId:Type.Optional(Type.String()),replyTo:Type.Optional(Type.String()),contextRefs:Type.Optional(Type.Array(Type.String())),idempotencyKey:Type.Optional(Type.String())}),async execute(_id,p){const r=await api('/v1/send','POST',{from:id,to:p.to,text:p.text,taskId:p.taskId,threadId:p.threadId,replyTo:p.replyTo,contextRefs:p.contextRefs,idempotencyKey:p.idempotencyKey});return {content:[{type:'text',text:`Queued ${r.message.id} to ${p.to}; delivery is tracked separately from completion.`}],details:r.message}}});
  pi.registerTool({name:'link_inbox',label:'Agent Link inbox',description:'Read unacknowledged messages addressed to this agent, including messages already presented in the current turn.',parameters:Type.Object({}),async execute(){const ms=await inbox('&recover=1');return {content:[{type:'text',text:ms.length?JSON.stringify(ms):'No unacknowledged messages.'}],details:{count:ms.length}}}});
  pi.registerTool({name:'link_ack',label:'Agent Link acknowledge',description:'Mark a received message handled after acting on it.',parameters:Type.Object({id:Type.String()}),async execute(_id,p){const r=await api('/v1/ack','POST',{agent:id,sessionId,id:p.id});return {content:[{type:'text',text:`Acknowledged ${r.id}.`}]}}});
  pi.registerTool({name:'link_history',label:'Agent Link history',description:'Review recent messages sent or received by this agent.',parameters:Type.Object({}),async execute(){const r=await api(`/v1/history?agent=${encodeURIComponent(id)}`);return {content:[{type:'text',text:JSON.stringify(r.messages)}]}}});
  pi.registerTool({name:'link_tasks',label:'Agent Link tasks',description:'Create/list tasks, claim a task, update task status, or add a progress note.',parameters:Type.Object({action:Type.Union([Type.Literal('list'),Type.Literal('create'),Type.Literal('claim'),Type.Literal('update'),Type.Literal('note')]),taskId:Type.Optional(Type.String()),title:Type.Optional(Type.String()),description:Type.Optional(Type.String()),assignee:Type.Optional(Type.String()),status:Type.Optional(Type.Union([Type.Literal('open'),Type.Literal('claimed'),Type.Literal('blocked'),Type.Literal('done'),Type.Literal('cancelled')])),note:Type.Optional(Type.String())}),async execute(_id,p){if(p.action==='create'){const r=await api('/v1/tasks','POST',{agent:id,title:p.title,description:p.description,assignee:p.assignee});return {content:[{type:'text',text:JSON.stringify(r.task)}]}}if(p.action==='list')return {content:[{type:'text',text:JSON.stringify((await api(`/v1/tasks?agent=${encodeURIComponent(id)}`)).tasks)}]};if(!p.taskId)return {content:[{type:'text',text:'taskId is required'}],isError:true};const data=p.action==='claim'?{assignee:id,status:'claimed',agent:id,note:p.note||`Claimed by ${name}`} : p.action==='note'?{agent:id,note:p.note}: {agent:id,assignee:p.assignee,status:p.status,note:p.note};const r=await api(`/v1/tasks/${encodeURIComponent(p.taskId)}`,'POST',data);return {content:[{type:'text',text:JSON.stringify(r.task)}]}}});
}
