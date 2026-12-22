import { spawn } from 'node:child_process';
import crypto from 'node:crypto';

const binary = process.argv[2];
if (!binary) throw Error('native link executable path required');
const nonce = crypto.randomUUID().slice(0, 8);
const id = `mcp-smoke-${nonce}`;
const child = spawn(binary, ['mcp', 'serve'], { env: { ...process.env, AGENT_LINK_ID: id, AGENT_LINK_NAME: id, AGENT_LINK_WORKSPACE: 'mcp-smoke' }, stdio: ['pipe', 'pipe', 'pipe'] });
let buffer = '';
let nextId = 1;
const pending = new Map();
let stderr = '';
child.stderr.setEncoding('utf8');
child.stderr.on('data', chunk => { stderr += chunk; });
child.stdout.setEncoding('utf8');
child.stdout.on('data', chunk => {
  buffer += chunk;
  while (buffer.includes('\n')) {
    const at = buffer.indexOf('\n');
    const line = buffer.slice(0, at);
    buffer = buffer.slice(at + 1);
    try {
      const response = JSON.parse(line);
      const resolve = pending.get(response.id);
      if (resolve) { pending.delete(response.id); resolve(response); }
    } catch {}
  }
});
function request(method, params = {}) {
  const requestId = nextId++;
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => { pending.delete(requestId); reject(Error(`MCP timeout: ${method}\n${stderr}`)); }, 3000);
    pending.set(requestId, response => { clearTimeout(timeout); resolve(response); });
    child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id: requestId, method, params })}\n`);
  });
}
async function tool(name, arguments_ = {}) {
  const response = await request('tools/call', { name, arguments: arguments_ });
  if (response.result?.isError) throw Error(response.result.content?.[0]?.text || `${name} failed`);
  return JSON.parse(response.result.content[0].text);
}
function assert(condition, message) { if (!condition) throw Error(message); }
try {
  const initialized = await request('initialize', { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'smoke', version: '1' } });
  assert(initialized.result?.serverInfo?.name === 'agent-link', 'MCP initialize failed');
  assert(initialized.result.instructions.includes('link_requests')&&initialized.result.instructions.includes('actual tool calls'),'startup operating contract missing');
  child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' })}\n`);
  const tools = await request('tools/list');
  assert(tools.result.tools.some(item => item.name === 'link_send'), 'link_send tool missing');
  assert(tools.result.tools.some(item => item.name === 'link_spawn') === (process.env.AGENT_LINK_HERDR === '1'), 'spawn tool opt-in mismatch');
  const help = await tool('link_help');
  assert(help.identity === id && help.reference.includes('link_send'), 'tool reference missing');
  const sent = await tool('link_send', { to: id, text: 'MCP round trip', threadId: `thread-${nonce}`, contextRefs: ['file:brief'] });
  const inbox = await tool('link_inbox');
  assert(inbox.length === 1 && inbox[0].id === sent.id && inbox[0].threadId === `thread-${nonce}`, 'MCP message round trip failed');
  await tool('link_ack', { id: sent.id });
  const requestMessage = await tool('link_send',{to:id,text:'Return a draft',expectsReply:true});
  let rejected=false;try{await tool('link_ack',{id:requestMessage.id})}catch{rejected=true}
  assert(rejected,'MCP premature acknowledgement accepted');
  const replied=await tool('link_reply',{id:requestMessage.id,text:'Draft result'});assert(replied.acknowledged===requestMessage.id,'reply did not acknowledge atomically');
  const status=await tool('link_status');assert(status.self.id===id,'identity snapshot failed');
  await tool('link_ack',{id:requestMessage.id});
  const requests=await tool('link_requests');assert(requests.some(r=>r.id===requestMessage.id&&r.requestStatus==='answered'),'MCP request tool failed');
  const task = await tool('link_tasks', { action: 'create', title: 'Optional MCP task' });
  assert(task.status === 'open', 'MCP task tool failed');
  const listed = await tool('link_tasks', { action: 'list' });
  assert(listed.some(item => item.id === task.id), 'MCP task list failed');
  console.log('PASS: native MCP initialize, tool discovery, freeform message round trip, ack, and optional task tools.');
} finally {
  child.kill('SIGTERM');
  await new Promise(resolve => child.once('exit', resolve));
}
