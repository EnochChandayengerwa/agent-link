import { DatabaseSync } from 'node:sqlite';
import { mkdtempSync, writeFileSync, readFileSync, existsSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';

const binary = process.argv[2];
const home = mkdtempSync(join(tmpdir(), 'link-watch-'));
const thread = randomUUID();
const fake = join(home, 'fake-codex');
const log = join(home, 'calls.jsonl');
const env = { ...process.env, AGENT_LINK_HOME: home, WATCH_TEST_LOG: log };
const args = ['codex', 'watch', '--agent', 'receiver', '--thread', thread, '--codex', fake, '--once'];
const assert = (value, why) => { if (!value) throw Error(why); };
const run = () => spawnSync(binary, args, { env, encoding: 'utf8', timeout: 25000 });
try {
  writeFileSync(fake, `#!/bin/sh\nexec '${process.execPath}' -e 'require("node:fs").appendFileSync(process.env.WATCH_TEST_LOG,JSON.stringify(process.argv.slice(1))+"\\n");process.exit(Number(process.env.WATCH_TEST_EXIT||0))' -- "$@"\n`, { mode: 0o700 });
  // The first invocation initializes the schema and refuses an unknown identity.
  assert(run().status !== 0, 'watcher accepted unknown agent');
  const db = new DatabaseSync(join(home, 'link.sqlite'));
  db.prepare('INSERT INTO agents(id,name,harness,workspace,status,last_seen) VALUES(?,?,?,?,?,?)').run('receiver','receiver','mcp','test','online',Date.now());
  const insert = (id, text, ack = null) => db.prepare('INSERT INTO messages(id,from_id,to_id,text,created,acknowledged) VALUES(?,?,?,?,?,?)').run(id,'sender','receiver',text,Date.now(),ack);
  insert('first', 'Literal $() and `backticks` must be passed as data.');
  insert('already-acked', 'skip', Date.now());
  assert(run().status === 0, 'queue failed');
  assert(run().status === 0, 'second watch failed');
  const calls = readFileSync(log,'utf8').trim().split('\n').map(JSON.parse);
  assert(calls.length === 1, 'duplicate queue call');
  assert(!calls[0].includes('--resume') && calls[0].includes(thread), 'queue target wrong or competing writer resume was enabled');
  const prompt = calls[0][calls[0].indexOf('--message')+1];
  assert(prompt.includes('Literal $()') && !prompt.includes('already-acked'), 'message payload or ack filtering failed');
  assert(db.prepare('SELECT acknowledged FROM messages WHERE id=?').get('first').acknowledged === null, 'watcher acknowledged work before agent acted');
  insert('failure', 'retry me');
  env.WATCH_TEST_EXIT = '1';
  for(let i=0;i<3;i++) { assert(run().status === 0, 'watcher crashed on queue failure'); db.exec("UPDATE codex_wakeups SET next_attempt=0 WHERE message_id='failure'"); }
  const failed = db.prepare("SELECT state,attempts FROM codex_wakeups WHERE message_id='failure'").get();
  assert(failed.state === 'failed' && failed.attempts === 3, 'queue retries not bounded');
  insert('uncertain','do not duplicate');
  db.prepare('INSERT INTO codex_wakeups(thread_id,message_id,state,attempts) VALUES(?,?,?,?)').run(thread,'uncertain','uncertain',1);
  const before = readFileSync(log,'utf8'); run();
  assert(readFileSync(log,'utf8') === before, 'uncertain submission was automatically duplicated');
  env.WATCH_TEST_EXIT='0';insert('headless-opt-in','Explicit headless resume');
  const headless=spawnSync(binary,[...args,'--resume'],{env,encoding:'utf8',timeout:25000});assert(headless.status===0,'headless opt-in failed');
  assert(readFileSync(log,'utf8').trim().split('\n').map(JSON.parse).at(-1).includes('--resume'),'explicit headless resume not forwarded');
  db.close();
  console.log('PASS: Codex queue target/payload, durable duplicate suppression, ack filtering, separate acknowledgement, bounded retries, and uncertain recovery.');
} finally { rmSync(home, { recursive:true, force:true }); }
