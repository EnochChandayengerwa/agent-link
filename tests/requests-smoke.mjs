import http from 'node:http';
import {spawnSync} from 'node:child_process';
import {DatabaseSync} from 'node:sqlite';
import {join} from 'node:path';
const db=new DatabaseSync(join(process.env.AGENT_LINK_HOME,'link.sqlite'));
const a='requests-a-'+process.pid,b='requests-b-'+process.pid,c='requests-c-'+process.pid;
const ok=(v,m)=>{if(!v)throw Error(m)};
function call(route,method='GET',data){return new Promise((resolve,reject)=>{const raw=JSON.stringify(data||{});const req=http.request({socketPath:process.env.AGENT_LINK_SOCKET,path:route,method,headers:{'content-type':'application/json'}},res=>{let body='';res.on('data',x=>body+=x);res.on('end',()=>resolve({...JSON.parse(body),httpStatus:res.statusCode}))});req.on('error',reject);req.end(method==='POST'?raw:undefined)})}
try {
 for(const id of [a,b,c])ok((await call('/v1/register','POST',{id,workspace:'requests-test'})).httpStatus===200,'register failed');
 const ask=await call('/v1/send','POST',{from:a,to:b,text:'Write a chorus and return it.',expectsReply:true,replyTimeoutSeconds:30});
 ok(ask.message.expectsReply===true&&ask.message.replyDue>Date.now(),'request envelope missing');
 ok((await call('/v1/ack','POST',{agent:b,id:ask.message.id})).httpStatus===409,'premature acknowledgement accepted');
 ok((await call('/v1/send','POST',{from:c,to:a,text:'Wrong responder',replyTo:ask.message.id})).httpStatus===400,'unrelated responder accepted');
 const expire=()=>db.prepare('UPDATE messages SET reply_due=? WHERE id=?').run(Date.now()-1,ask.message.id);
 expire();
 const pair=await Promise.all([call('/v1/recover','POST',{agent:a}),call('/v1/recover','POST',{agent:b})]);
 ok(pair.reduce((n,r)=>n+r.reminders,0)===1,'concurrent recovery duplicated reminder');
 expire();ok((await call('/v1/recover','POST',{agent:a})).reminders===1,'second reminder missing');
 expire();const exhausted=await call('/v1/recover','POST',{agent:a});ok(exhausted.reminders===0&&exhausted.stalls===1,'bounded recovery did not report stall to sender');ok((await call('/v1/recover','POST',{agent:a})).stalls===0,'stall report duplicated');
 let listed=await call('/v1/requests?agent='+a);ok(listed.requests[0].requestStatus==='stalled','exhaustion not observable');
 const reminders=db.prepare("SELECT * FROM messages WHERE kind='reminder' AND request_id=?").all(ask.message.id);
 ok(reminders.length===2&&reminders.every(m=>m.from_id===a&&m.to_id===b),'sender-driven recovery misrouted reminders');
 const reply=await call('/v1/reply','POST',{agent:b,id:reminders[0].id,text:'Here is the chorus draft.'});ok(reply.httpStatus===200&&reply.acknowledged===ask.message.id,'reply to reminder did not resolve original');
 const retry=await call('/v1/reply','POST',{agent:b,id:ask.message.id,text:'Here is the chorus draft.'});ok(retry.message.id===reply.message.id,'identical reply duplicated');
 ok(reply.message.expectsReply===false,'result erroneously requests another reply');
 ok((await call('/v1/reply','POST',{agent:c,id:ask.message.id,text:'Wrong actor'})).httpStatus===400,'unrelated agent replied');
 const inferred=await call('/v1/send','POST',{from:b,replyTo:ask.message.id,text:'Additional detail'});ok(inferred.httpStatus===202&&inferred.message.to===a,'recipient inference from replyTo failed');

 ok((await call('/v1/ack','POST',{agent:b,id:ask.message.id})).httpStatus===200,'ack rejected after reply');
 listed=await call('/v1/requests?agent='+a);ok(listed.requests[0].requestStatus==='answered','reply not correlated');
 const cancelled=await call('/v1/send','POST',{from:a,to:b,text:'Another request',expectsReply:true});
 ok((await call('/v1/requests/cancel','POST',{agent:c,id:cancelled.message.id})).httpStatus===404,'non-owner cancelled request');
 ok((await call('/v1/requests/cancel','POST',{agent:a,id:cancelled.message.id})).httpStatus===200,'cancel failed');
 db.prepare('UPDATE messages SET reply_due=0 WHERE id=?').run(cancelled.message.id);
 ok((await call('/v1/recover','POST',{agent:b})).reminders===0,'cancelled request generated reminder');
 const plain=await call('/v1/send','POST',{from:a,to:b,text:'FYI only'});ok((await call('/v1/ack','POST',{agent:b,id:plain.message.id})).httpStatus===200,'plain messages forced to reply');
 const legacy=await call('/v1/send','POST',{from:a,to:b,text:'Legacy request',expectsReply:true});
 db.prepare("INSERT INTO messages(id,from_id,to_id,text,created,kind) VALUES(?,?,?,?,?,'reminder')").run('legacy-bug-'+process.pid,a,a,'Link follow-up: request '+legacy.message.id+' still has no correlated reply.',Date.now());
 const repair=spawnSync(process.argv[2],['doctor','--repair','--workspace','requests-test'],{env:process.env,encoding:'utf8'});ok(repair.status===0,repair.stderr);ok(JSON.parse(repair.stdout).issues.length===1,'legacy misroute not found');
 ok(db.prepare('SELECT kind FROM messages WHERE id=?').get('legacy-bug-'+process.pid).kind==='obsolete','legacy bad reminder not retired');
 ok(db.prepare('SELECT acknowledged FROM messages WHERE id=?').get(legacy.message.id).acknowledged===null,'repair falsely completed original work');
 console.log('PASS: optional reply tracking, premature-ack rejection, correlation, concurrent durable reminders, finite recovery, cancellation, and plain-message compatibility.');
}finally{for(const id of [a,b,c]){db.prepare('DELETE FROM messages WHERE from_id=? OR to_id=?').run(id,id);db.prepare('DELETE FROM agents WHERE id=?').run(id)}db.close()}
