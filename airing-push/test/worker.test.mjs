import assert from 'node:assert/strict';
import {createHmac, randomBytes} from 'node:crypto';
import test from 'node:test';
import worker, {AiringSchedule} from '../index.mjs';

const key = randomBytes(32).toString('hex');
const device = randomBytes(16).toString('hex');
const origin = 'https://mirushin.emp0ry.com';
const sign = text => createHmac('sha256', key).update(text).digest('hex');

function request(path, data = {}) {
  const url = 'https://test.example.workers.dev/v1/' + path;
  const body = JSON.stringify({
    device, nonce:randomBytes(16).toString('hex'), time:Date.now(), ...data,
  });
  return new Request(url, {
    method:'POST', body,
    headers:{
      Origin:origin, 'Content-Type':'application/json',
      'Content-Length':String(Buffer.byteLength(body)),
      'X-Push-Signature':sign('POST\n'+url+'\n'+body),
    },
  });
}

const env = {PAIRING_KEY:key, LIMIT:{limit:async () => ({success:true})}};

test('invalid requests never reach a device queue', async () => {
  const preflight = new Request(request('pair').url, {method:'OPTIONS', headers:{Origin:origin}});
  const cors = await worker.fetch(preflight, {});
  assert.equal(cors.status, 204);
  assert.match(cors.headers.get('Access-Control-Allow-Headers'), /x-push-signature/);
  assert.equal((await worker.fetch(request('pair'), {})).status, 503);
  const unsigned = request('pair');
  unsigned.headers.delete('X-Push-Signature');
  assert.equal((await worker.fetch(unsigned, env)).status, 401);
  const stale = request('pair', {time:Date.now()-120000});
  assert.equal((await worker.fetch(stale, env)).status, 400);
  const extra = request('pair', {title:'private'});
  assert.equal((await worker.fetch(extra, env)).status, 400);
  assert.equal((await worker.fetch(request('schedule', {endpoint:'https://example.org', times:[]}), env)).status, 400);
});

test('scheduled empty push uses the public key verified at setup', async t => {
  const data = new Map();
  const storage = {
    get:k=>data.get(k), put:(k,v)=>data.set(k,v), delete:k=>data.delete(k),
    deleteAll:()=>data.clear(), setAlarm:at=>data.set('alarm',at), deleteAlarm:()=>data.delete('alarm'),
  };
  const queue = new AiringSchedule({storage,blockConcurrencyWhile:fn=>fn()});
  const SCHEDULE = {
    idFromName:id=>id,
    get(id) {
      assert.equal(id,device);
      return {fetch:(url,options)=>queue.fetch(new Request(url,options))};
    },
  };
  const send = req => worker.fetch(req, {...env,SCHEDULE});
  const pair = request('pair');
  const signature = pair.headers.get('X-Push-Signature');
  const {publicKey,proof} = await (await send(pair)).json();
  assert.equal(proof,sign('paired\n'+signature+'\n'+publicKey));
  const endpoint = 'https://web.push.apple.com/'+randomBytes(32).toString('hex');
  const due = (Math.floor(Date.now()/60000)+2)*60000;
  const schedule = request('schedule', {endpoint,times:[due]});
  const duplicate = schedule.clone();
  assert.equal((await send(schedule)).status, 204);
  assert.equal((await send(duplicate)).status, 409);
  assert.equal(data.get('alarm'),due);

  const sent = t.mock.method(globalThis,'fetch',async () => new Response(null,{status:201}));
  t.mock.method(Date,'now',()=>due);
  await queue.alarm();
  assert.equal(sent.mock.callCount(),1);
  const [target,init] = sent.mock.calls[0].arguments;
  assert.equal(target,endpoint);
  assert.equal(init.body,undefined);
  assert.equal(init.headers.Authorization.split(', k=')[1],publicKey);
  assert.equal(data.has('queue'),false);
  assert.equal(data.has('alarm'),false);
  assert.equal((await send(request('disconnect'))).status,204);
  assert.equal(data.size,0);
});
