import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import test from 'node:test';
import {runInNewContext} from 'node:vm';

const read=path=>readFile(new URL('../../'+path,import.meta.url));
const sha=data=>createHash('sha256').update(data).digest('hex');

test('the worker is the official drift 2.36.0 file behind the storage guard',async()=>{
  const guard=await read('tool/web_database/storage_guard.js');
  const worker=await read('web/drift_worker.js');
  assert.ok(worker.subarray(0,guard.length).equals(guard));
  assert.equal(sha(worker.subarray(guard.length)),'cebb509de894b51b0d3afb424a4c7576de42f0b0929a2f9fa83711fc029ff46d');
});

test('SQLite is the official build for the locked Dart package',async()=>{
  // The page loads it too, so a build for a newer package would fail to start.
  assert.match(String(await read('pubspec.lock')),/\n  sqlite3:\n(    .*\n)*    version: "3\.5\.2"\n/);
  assert.equal(sha(await read('web/sqlite3.wasm')),'13d3f11d05b39ba0618a7115fb41640a5d48b6300f5d3f325f554b42bd6688a4');
});

test('a dropped write stops later writes and notifies the page',async()=>{
  const messages=[];
  let channel,closed=0;
  class IDBDatabase {
    name='library'; open=true;
    close() { this.open=false; }
    transaction() {
      if (!this.open) throw new Error('InvalidStateError');
      return this.last=new EventTarget();
    }
  }
  runInNewContext(String(await read('tool/web_database/storage_guard.js')),{
    IDBDatabase,self:{close() { closed++; }},
    BroadcastChannel:class { constructor() { channel=this; } postMessage(name) { messages.push(name); } },
  });
  const db=new IDBDatabase();
  db.transaction(['blocks'],'readonly').dispatchEvent(new Event('abort'));
  db.transaction(['blocks'],'readwrite').dispatchEvent(new Event('complete'));
  assert.equal(db.open,true);
  assert.deepEqual(messages,[]);
  db.transaction(['blocks'],'readwrite').dispatchEvent(new Event('abort'));
  assert.equal(db.open,false);
  assert.deepEqual(messages,['library']);
  assert.throws(()=>db.transaction(['blocks'],'readwrite'),/InvalidStateError/);
  assert.equal(messages.length,2);
  channel.onmessage({data:'library'});
  assert.equal(closed,0);
  channel.onmessage({data:'reload'});
  assert.equal(closed,1);
});
