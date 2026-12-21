import http from 'node:http';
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
 const pair=await Promise.all([call('/v1/recover','POST',{agent:b}),call('/v1/recover','POST',{agent:b})]);
 ok(pair.reduce((n,r)=>n+r.reminders,0)===1,'concurrent recovery duplicated reminder');
 expire();ok((await call('/v1/recover','POST',{agent:b})).reminders===1,'second reminder missing');
 expire();const exhausted=await call('/v1/recover','POST',{agent:a});ok(exhausted.reminders===0&&exhausted.stalls===1,'bounded recovery did not report stall to sender');ok((await call('/v1/recover','POST',{agent:a})).stalls===0,'stall report duplicated');
 let listed=await call('/v1/requests?agent='+a);ok(listed.requests[0].requestStatus==='stalled','exhaustion not observable');
 const reply=await call('/v1/send','POST',{from:b,to:a,text:'Here is the chorus draft.',replyTo:ask.message.id});ok(reply.httpStatus===202,'reply failed');
 ok((await call('/v1/ack','POST',{agent:b,id:ask.message.id})).httpStatus===200,'ack rejected after reply');
 listed=await call('/v1/requests?agent='+a);ok(listed.requests[0].requestStatus==='answered','reply not correlated');
 const cancelled=await call('/v1/send','POST',{from:a,to:b,text:'Another request',expectsReply:true});
 ok((await call('/v1/requests/cancel','POST',{agent:c,id:cancelled.message.id})).httpStatus===404,'non-owner cancelled request');
 ok((await call('/v1/requests/cancel','POST',{agent:a,id:cancelled.message.id})).httpStatus===200,'cancel failed');
 db.prepare('UPDATE messages SET reply_due=0 WHERE id=?').run(cancelled.message.id);
 ok((await call('/v1/recover','POST',{agent:b})).reminders===0,'cancelled request generated reminder');
 const plain=await call('/v1/send','POST',{from:a,to:b,text:'FYI only'});ok((await call('/v1/ack','POST',{agent:b,id:plain.message.id})).httpStatus===200,'plain messages forced to reply');
 console.log('PASS: optional reply tracking, premature-ack rejection, correlation, concurrent durable reminders, finite recovery, cancellation, and plain-message compatibility.');
}finally{for(const id of [a,b,c]){db.prepare('DELETE FROM messages WHERE from_id=? OR to_id=?').run(id,id);db.prepare('DELETE FROM agents WHERE id=?').run(id)}db.close()}
