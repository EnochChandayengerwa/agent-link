import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const binary = process.argv[2];
assert(binary, 'Pass the agent-link binary as the first argument');
const home = mkdtempSync(join(tmpdir(), 'link-handoff-'));

// Each call opens the same SQLite store from a fresh MCP process and session.
// No in-memory state or long-lived daemon can carry the handoff.
function call(agent, name, args = {}) {
  const env = {
    ...process.env, AGENT_LINK_HOME: home, AGENT_LINK_SOCKET: join(home, 'link.sock'),
    AGENT_LINK_ID: agent, AGENT_LINK_NAME: agent, AGENT_LINK_WORKSPACE: 'handoff',
    AGENT_LINK_SESSION_ID: randomUUID(),
  };
  const input = [
    { id: 1, method: 'initialize', params: {
      protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'handoff', version: '1' },
    } },
    { method: 'notifications/initialized' },
    { id: 2, method: 'tools/call', params: { name, arguments: args } },
  ].map(request => JSON.stringify({ jsonrpc: '2.0', ...request })).join('\n') + '\n';
  const proc = spawnSync(binary, ['mcp', 'serve'], { env, input, encoding: 'utf8', timeout: 5000 });
  if (proc.error) throw proc.error;
  assert.equal(proc.status, 0, proc.stderr);
  const response = proc.stdout.trim().split('\n').map(JSON.parse).find(r => r.id === 2);
  assert(response?.result, proc.stdout);
  const text = response.result.content[0].text;
  if (response.result.isError) throw Error(text);
  return JSON.parse(text);
}

try {
  const task = call('lead', 'link_tasks', { action: 'create', title: 'Check patch' });
  assert.equal(task.status, 'open');
  const claim = { action: 'claim', taskId: task.id };
  assert.equal(call('worker', 'link_tasks', claim).status, 'claimed');
  assert.throws(() => call('lead', 'link_tasks', claim), /already claimed/);

  const request = {
    to: 'worker', text: 'Check both artifacts', expectsReply: true,
    taskId: task.id, threadId: 'review', idempotencyKey: 'review-v2',
    contextRefs: ['artifact://patch/v2', 'artifact://tests/report'],
  };
  const sent = call('lead', 'link_send', request);
  assert.equal(call('lead', 'link_send', request).id, sent.id);
  assert.throws(() => call('lead', 'link_send', { ...request, text: 'Different assignment' }), /idempotencyKey/);
  for (let session = 0; session < 2; session++) {
    const inbox = call('worker', 'link_inbox');
    assert.deepEqual(inbox.map(m => m.id), [sent.id]);
    for (const key of ['taskId', 'threadId', 'contextRefs', 'expectsReply']) {
      assert.deepEqual(inbox[0][key], request[key], key);
    }
  }

  const note = request.contextRefs[1];
  call('worker', 'link_tasks', { action: 'update', taskId: task.id, status: 'done', note });
  const reply = { id: sent.id, text: 'Verified' };
  const result = call('worker', 'link_reply', reply);
  assert.equal(result.acknowledged, sent.id);
  assert.deepEqual(call('worker', 'link_inbox'), []);
  assert.equal(call('worker', 'link_reply', reply).message.id, result.message.id);
  const responses = call('lead', 'link_inbox');
  assert.deepEqual(responses.map(m => [m.id, m.replyTo]), [[result.message.id, sent.id]]);
  const tasks = call('lead', 'link_tasks', { action: 'list' });
  assert.equal(tasks.length, 1);
  assert.equal(tasks[0].id, task.id);
  assert.equal(tasks[0].status, 'done');
  assert.equal(tasks[0].assignee, 'worker');
  assert.deepEqual(tasks[0].notes.map(n => [n.agent, n.text]), [['worker', note]]);
  console.log('PASS: task handoff, artifact references and idempotent retries across MCP restarts.');
} finally {
  rmSync(home, { recursive: true, force: true });
}
