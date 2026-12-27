import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { nodeHandler } from '../../src/index.ts';
import { MemoryStore } from '../../src/memory.ts';
import type { SyncStore } from '../../src/store.ts';
import type { Change } from './shop.ts';
import { Shop } from './shop.ts';

/**
 * The shop of the fixtures as a program, for tests of clients.
 *
 * It prints its port. `POST /control` with an action of the fixtures as JSON
 * changes something on the server. `{"do": "disturb", "lose": 0.2, "drop": 0.2}`
 * loses that share of the requests before, and of the answers after they had an
 * effect. With HEADWATER_TEST_DATABASE and a name of a schema as an argument, it
 * saves in PostgreSQL, else in memory.
 */
let store: SyncStore<unknown> = new MemoryStore();
let close = async () => {};
const [schema, wantedPort = '0'] = process.argv.slice(2);
if (schema) {
  const { openSchema } = await import('./postgres.ts');
  const database = await openSchema(schema);
  store = database.store;
  close = database.close;
}
const shop = new Shop(store);
let lose = 0;
let drop = 0;
let streams = 0;

const server = createServer(async (request, response) => {
  if (request.url === '/control') {
    let text = '';
    for await (const part of request.setEncoding('utf8')) text += part;
    const action = JSON.parse(text);
    if (action.do === 'disturb') ({ lose = 0, drop = 0 } = action);
    else if (action.do === 'close') await close();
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
