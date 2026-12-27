import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { nodeHandler } from '../../src/index.ts';
import { MemoryStore } from '../../src/memory.ts';
import type { SyncStore } from '../../src/store.ts';
import type { Change } from './shop.ts';
import { Shop } from './shop.ts';

/**
 * The shop of the fixtures as a program, for tests from outside.
 *
 * It prints its port. `POST /control` takes the actions that
 * `headwater_conformance` needs, see protocol/v1/IMPLEMENTING.md. There is also
 * `{"do": "disturb", "lose": 0.2, "drop": 0.2}`, which loses that share of the
 * answers after they had an effect, and of the requests before.
 *
 * With HEADWATER_TEST_DATABASE and the name of a database as an argument, it
 * saves in PostgreSQL, else in memory.
 */
let store: SyncStore<unknown> = new MemoryStore();
let close = async () => {};
let empty = async () => void (store = new MemoryStore());
const [name, wantedPort = '0'] = process.argv.slice(2);
if (name) {
  const { openDatabase } = await import('./postgres.ts');
  const database = await openDatabase(name);
  store = database.store;
  close = database.close;
  empty = async () => {
    await database.pool.query(
      'TRUNCATE headwater_partitions, headwater_records, headwater_changes, headwater_receipts',
    );
  };
}
let shop = new Shop(store);
let lose = 0;
let drop = 0;
let streams = 0;

const server = createServer(async (request, response) => {
  if (request.url === '/control') {
    let text = '';
    for await (const part of request.setEncoding('utf8')) text += part;
    const action = JSON.parse(text);
    if (action.do === 'disturb') ({ lose = 0, drop = 0 } = action);
    else if (action.do === 'reset') {
      await shop.sync.close();
      await empty();
      shop = new Shop(store);
    } else if (action.do === 'close') await close();
    else if (action.do === 'streams') return void response.end(`${streams}`);
    else await shop.do(action as Change);
    return void response.end('done');
  }
  if (Math.random() < drop) return void request.socket.destroy();
  if (request.url!.includes('/subscribe')) {
    streams++;
    response.once('close', () => streams--);
  } else if (Math.random() < lose) {
    // The server does its work, but nobody hears of it.
    response.writeHead = () => response;
    response.write = () => true;
    response.end = () => (request.socket.destroy(), response);
    response.flushHeaders = () => {};
  }
  nodeHandler(shop.sync)(request, response);
});
server.listen(Number(wantedPort), '127.0.0.1', () => {
  console.log((server.address() as AddressInfo).port);
});
// It ends with the test that started it.
process.stdin.on('end', () => process.exit()).resume();
