import http from 'node:http';
import crypto from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import os from 'node:os';
import path from 'node:path';
const socket=process.env.AGENT_LINK_SOCKET||path.join(os.homedir(),'.agent-link','link.sock');
const home=process.env.AGENT_LINK_HOME||path.join(os.homedir(),'.agent-link');
const nonce=crypto.randomUUID().slice(0,8),a=`smoke-a-${nonce}`,b=`smoke-b-${nonce}`,x=`smoke-x-${nonce}`,sessionA=`session-a-${nonce}`,sessionB=`session-b-${nonce}`,sessionB2=`session-b2-${nonce}`;
function call(route,method='GET',data){return new Promise((resolve,reject)=>{const raw=data?JSON.stringify(data):'';const req=http.request({socketPath:socket,path:route,method,headers:{'content-type':'application/json','content-length':Buffer.byteLength(raw)}},res=>{let body='';res.on('data',c=>body+=c);res.on('end',()=>{let parsed;try{parsed=JSON.parse(body)}catch{parsed={}}resolve({status:res.statusCode,body:parsed})})});req.on('error',reject);if(raw)req.write(raw);req.end()})}
function assert(ok,msg){if(!ok)throw Error(msg)}
const db=new DatabaseSync(path.join(home,'link.sqlite'));
try{
for(const [id,workspace,sessionId] of [[a,'smoke',sessionA],[b,'smoke',sessionB],[x,'other',`session-x-${nonce}`]])assert((await call('/v1/register','POST',{id,name:id,harness:'smoke',workspace,sessionId})).status===200,'register '+id);
const peers=await call('/v1/agents?workspace=smoke');assert(peers.body.agents.some(agent=>agent.id===a)&&!peers.body.agents.some(agent=>agent.id===x),'peer listing leaked across workspace');
const crossWorkspace=await call('/v1/send','POST',{from:a,to:x,text:'must be rejected'});assert(crossWorkspace.status===403,'cross-workspace message was accepted');
const prior=await call('/v1/send','POST',{from:b,to:a,text:'prior message'});
const sent=await call('/v1/send','POST',{from:a,to:b,text:'smoke hello',threadId:'thread-'+nonce,replyTo:prior.body.message.id,contextRefs:['artifact://brief'],idempotencyKey:nonce});const duplicate=await call('/v1/send','POST',{from:a,to:b,text:'smoke hello',threadId:'thread-'+nonce,replyTo:prior.body.message.id,contextRefs:['artifact://brief'],idempotencyKey:nonce});assert(sent.body.message.id===duplicate.body.message.id,'idempotency key duplicated message');
assert(sent.body.message.threadId==='thread-'+nonce&&sent.body.message.replyTo===prior.body.message.id&&sent.body.message.contextRefs[0]==='artifact://brief','message envelope metadata lost');
const inbox=await call(`/v1/inbox?agent=${b}&session=${sessionB}`);assert(inbox.body.messages.length===1&&inbox.body.messages[0].from===a,'message not delivered');const duplicateInbox=await call(`/v1/inbox?agent=${b}&session=${sessionB}`);assert(duplicateInbox.body.messages.length===0,'session received a duplicate automatic delivery');
assert((await call('/v1/ack','POST',{agent:b,id:sent.body.message.id})).status===200,'ack failed');
const restartMessage=await call('/v1/send','POST',{from:a,to:b,text:'session restart recovery'});assert(restartMessage.status===202,'restart test message was not queued');assert((await call('/v1/inbox?agent='+b+'&session='+sessionB)).body.messages.length===1,'old session could not fetch new message');assert((await call('/v1/register','POST',{id:b,name:b,harness:'smoke',workspace:'smoke',sessionId:sessionB2})).status===200,'replacement session register failed');assert((await call(`/v1/inbox?agent=${b}&session=${sessionB}`)).status===409,'replaced session remained authorized');assert((await call(`/v1/inbox?agent=${b}&session=${sessionB2}`)).body.messages.length===1,'replacement session could not recover unacknowledged message');assert((await call('/v1/ack','POST',{agent:b,id:restartMessage.body.message.id})).status===200,'recovered message ack failed');
const task=await call('/v1/tasks','POST',{agent:a,title:'smoke task'});assert(task.status===201,'task create failed');const claim=await call(`/v1/tasks/${task.body.task.id}`,'POST',{agent:b,assignee:b,status:'claimed'});assert(claim.body.task.status==='claimed'&&claim.body.task.assignee===b,'claim failed');const conflict=await call(`/v1/tasks/${task.body.task.id}`,'POST',{agent:a,assignee:a,status:'claimed'});assert(conflict.status===409,'claim conflict not enforced');assert((await call(`/v1/tasks?agent=${x}`)).body.tasks.length===0,'task leaked across workspace');
const crossAssignee=await call(`/v1/tasks/${task.body.task.id}`,'POST',{agent:a,assignee:x});assert(crossAssignee.status===403,'cross-workspace task assignment was accepted');const crossCreate=await call('/v1/tasks','POST',{agent:a,title:'cross-workspace assignee',assignee:x});assert(crossCreate.status===403,'cross-workspace task creation was accepted');
const stored=db.prepare('select acknowledged from messages where id=?').get(sent.body.message.id);assert(stored?.acknowledged,'ack not durable');console.log('PASS: registration, workspace boundaries, message metadata, idempotency, session-bound delivery/restart recovery, ack, task create/claim/conflict.');
}finally{
const ids=[a,b,x];for(const id of ids){db.prepare('delete from agents where id=?').run(id);db.prepare('delete from messages where from_id=? or to_id=?').run(id,id)}db.prepare("delete from tasks where created_by like 'smoke-%'").run();db.close();
}
