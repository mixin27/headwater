import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { mock, test } from 'node:test';
import { nodeHandler, recordEdits, SyncServer } from '../src/index.ts';
import type { StoreWriter } from '../src/index.ts';
import { MemoryStore } from '../src/memory.ts';
import { call, product, pull, pullAll, push, sell } from './support/requests.ts';
import { Shop } from './support/shop.ts';

async function openShop(stock = 100) {
  const shop = new Shop(new MemoryStore());
  await shop.do({ do: 'put', record: product('1', stock) });
  return shop;
}

test('requests that are too large are refused before anything happens', async () => {
  const { sync } = await openShop();
  const many = Array.from({ length: 51 }, (_, i) => sell(`w-${i}`));
  const body = JSON.stringify({ writes: many });
  assert.deepEqual(await call(sync, 'push', { body }), {
    status: 413,
    body: { error: { code: 'too_large' } },
  });
  const long = JSON.stringify({ writes: [{ ...sell('w-1'), extra: 'x'.repeat(1024 * 1024) }] });
  assert.equal((await call(sync, 'push', { body: long })).status, 413);
  assert.equal((await push(sync, many.slice(0, 50))).length, 50);
  assert.equal((await pullAll(sync)).find((record) => record.id === '1')?.value?.stock, 50);
});

test('a write that cannot be understood does not stop the others', async () => {
  const { sync } = await openShop();
  const deep = `${'['.repeat(20_000)}${']'.repeat(20_000)}`;
  const operation = JSON.stringify(sell('w-9').operations[0]);
  const body = `{"writes": [
    {"id": "w-1", "operations": [{"name": "sell", "version": 1, "input": {"deep": ${deep}}}]},
    {"id": "w-2", "operations": [{"name": "constructor", "version": 1, "input": {}}]},
    {"id": "w-3", "operations": [{"name": "__proto__", "version": 1, "input": {}}]},
    {"id": "w-4", "operations": [${Array(101).fill(operation).join()}]},
    {"id": "w-5", "operations": [${operation}], "bases": [{"collection": "products", "id": "1", "revision": 1}]},
    {"id": "w-6", "operations": [${operation}], "bases": 7},
    {"id": "w-7", "operations": "all"},
    {"id": "w-9", "operations": [${operation}]}
  ]}`;
  const { results } = (await call(sync, 'push', { body })).body;
  assert.deepEqual(
    results.map((result: any) => result.code ?? result.status),
    [
      'invalid_write',
      'unsupported_operation',
      'unsupported_operation',
      'invalid_write',
      'invalid_write',
      'invalid_write',
      'invalid_write',
      'applied',
    ],
  );
});

test('an edit without a base, or of a field that is not listed, is refused', async () => {
  const { sync } = await openShop();
  const edit = (id: string, fields: object, bases: unknown[]) => ({
    id,
    operations: [{ name: 'products.edit', version: 1, input: { kind: 'change', id: '1', fields } }],
    bases,
  });
  const base = { collection: 'products', id: '1', revision: '1' };
  const results = await push(sync, [
    edit('w-1', { price: 1 }, []),
    edit('w-2', { owner: 'me' }, [base]),
    edit('w-3', { id: '2' }, [base]),
    edit('w-4', { price: 1 }, [base]),
  ]);
  assert.deepEqual(
    results.map((result) => result.code ?? result.status),
    ['invalid_write', 'invalid_input', 'invalid_input', 'applied'],
  );
});

test('a refusal undoes what the write did before', async () => {
  const { sync } = await openShop(3);
  const write = sell('w-1', 2);
  write.operations.push(sell('w-2', 2).operations[0]!);
  assert.deepEqual(await push(sync, [write]), [{ id: 'w-1', status: 'rejected', code: 'sold_out' }]);
  assert.deepEqual((await pullAll(sync)).map((record) => record.revision), ['1']);
});

test('an unexpected error keeps no receipt, and the write works later', async () => {
  let isBroken = true;
  const store = new MemoryStore();
  const errors: unknown[] = [];
  const sync = new SyncServer({
    store,
    authenticate: () => ({ partition: 'p', principal: 'a' }),
    feeds: { all: { collections: ['notes'] } },
    operations: {
      note: {
        parse: (input) => input,
        async run(input, write) {
          write.put('notes', 'n', input);
          if (isBroken) throw new Error('Broken');
        },
      },
    },
    onError: (error) => {
      errors.push(error);
      throw new Error('The log is full');
    },
  });
  const write = { id: 'w', operations: [{ name: 'note', version: 1, input: { a: 1 } }] };
  assert.deepEqual(await push(sync, [write]), [{ id: 'w', status: 'retry', afterMs: 5000 }]);
  assert.equal(errors.length, 1);
  isBroken = false;
  assert.equal((await push(sync, [write]))[0].status, 'applied');
});

test('if the store is down, reading says so and no write counts as refused', async () => {
  class BrokenStore extends MemoryStore {
    writes = 0;
    override read(): Promise<never> {
      return Promise.reject(new Error('Down'));
    }
    override write<T>(_: string, __: (writer: StoreWriter<undefined>) => Promise<T>): Promise<T> {
      this.writes++;
      return Promise.reject(new Error('Down'));
    }
  }
  const store = new BrokenStore();
  const { sync } = new Shop(store);
  assert.deepEqual(await pull(sync), { status: 503, body: { error: { code: 'unavailable' } } });
  const results = await push(sync, [sell('w-1'), sell('w-2'), sell('w-3')]);
  assert.deepEqual(results.map((result) => result.status), ['retry', 'retry', 'retry']);
  assert.equal(store.writes, 1, 'The others must not wait for a store that is down.');
});

test('a hidden record is removed on the device, and a new role reads everything again', async () => {
  let access = 'seller';
  const sync = new SyncServer({
    store: new MemoryStore(),
    authenticate: () => ({ partition: 'p', principal: 'a', access }),
    feeds: {
      shop: {
        collections: ['notes'],
        view: ({ value }, session) =>
          value.secret && session.access === 'seller' ? null : value,
      },
    },
    operations: {},
  });
  await sync.change('p', (changes) => {
    changes.put('notes', '1', { text: 'a' });
    changes.put('notes', '2', { text: 'b', secret: true });
  });
  const first = (await pull(sync)).body;
  assert.deepEqual(first.records.map((record: any) => record.id), ['1']);
  await sync.change('p', (changes) => changes.put('notes', '1', { text: 'a', secret: true }));
  const second = (await pull(sync, first.cursor)).body;
  assert.deepEqual(second.records, [
    { collection: 'notes', id: '1', revision: '2', removed: true },
  ]);
  access = 'manager';
  assert.equal((await pull(sync, second.cursor)).status, 410);
  assert.equal((await pullAll(sync)).length, 2);
});

test('receipts and changes are kept as long as configured', async () => {
  mock.timers.enable({ apis: ['Date'], now: 0 });
  try {
    const shop = new Shop(new MemoryStore(), { changeDays: 7 });
    await shop.do({ do: 'put', record: product('1', 100) });
    const cursor = (await pull(shop.sync)).body.cursor;
    const [first] = await push(shop.sync, [sell('w-1')]);
    const days = (count: number) => mock.timers.setTime(count * 24 * 60 * 60 * 1000);
    days(6.9);
    await shop.sync.prune();
    assert.equal((await pull(shop.sync, cursor)).status, 200);
    days(29.9);
    await shop.sync.prune();
    assert.equal((await pull(shop.sync, cursor)).status, 410);
    assert.deepEqual(await push(shop.sync, [sell('w-1')]), [first]);
    days(30.1);
    await shop.sync.prune();
    assert.notDeepEqual(await push(shop.sync, [sell('w-1')]), [first]);
  } finally {
    mock.timers.reset();
  }
});

test('a stream ends when the user loses access, and shows that it is alive', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  try {
    const shop = await openShop();
    const response = await shop.sync.handle(
      new Request('http://test/sync/v1/subscribe?feed=shop', {
        headers: { authorization: 'Bearer ben' },
      }),
    );
    const reader = response!.body!.pipeThrough(new TextDecoderStream()).getReader();
    assert.match((await reader.read()).value!, /^event: ready/);
    mock.timers.tick(25_000);
    assert.equal((await reader.read()).value, ':\n\n');
    await shop.do({ do: 'revoke', user: 'ben' });
    mock.timers.tick(25_000);
    assert.equal((await reader.read()).value, ':\n\n');
    assert.equal((await reader.read()).done, true);
  } finally {
    mock.timers.reset();
  }
});

test('a hint goes only to those who can read what changed', async () => {
  const sync = new SyncServer({
    store: new MemoryStore(),
    authenticate: () => ({ partition: 'p', principal: 'a' }),
    feeds: { one: { collections: ['x'] }, two: { collections: ['y'] } },
    operations: {},
  });
  const response = await sync.handle(new Request('http://test/sync/v1/subscribe?feed=one'));
  let text = '';
  const reading = (async () => {
    for await (const part of response!.body!.pipeThrough(new TextDecoderStream())) text += part;
  })();
  await sync.change('other', (changes) => changes.put('x', '1', {}));
  await sync.change('p', (changes) => changes.put('y', '1', {}));
  await new Promise((done) => setTimeout(done, 20));
  assert.equal(text, 'event: ready\ndata: {}\n\n');
  await sync.change('p', (changes) => changes.put('x', '1', {}));
  await sync.close();
  await reading;
  assert.match(text, /changed\ndata: {"feeds":\["one"\]}/);
});

test('a stream is ready only when no change can be missed', async () => {
  let listen = () => {};
  class SlowStore extends MemoryStore {
    override async listen(onChange: Parameters<MemoryStore['listen']>[0]) {
      await new Promise<void>((done) => (listen = done));
      return super.listen(onChange);
    }
  }
  const { sync } = new Shop(new SlowStore());
  let isOpen = false;
  const opening = sync
    .handle(
      new Request('http://test/sync/v1/subscribe?feed=shop', {
        headers: { authorization: 'Bearer anna' },
      }),
    )
    .then(() => (isOpen = true));
  await new Promise((done) => setTimeout(done, 20));
  assert.equal(isOpen, false);
  listen();
  await opening;
  await sync.close();
});

test('many changes at once become few hints', async () => {
  const shop = new Shop(new MemoryStore(), { hintInterval: 50 });
  const response = await shop.sync.handle(
    new Request('http://test/sync/v1/subscribe?feed=shop', {
      headers: { authorization: 'Bearer anna' },
    }),
  );
  let text = '';
  const reading = (async () => {
    for await (const part of response!.body!.pipeThrough(new TextDecoderStream())) text += part;
  })();
  for (let i = 0; i < 100; i++) await shop.do({ do: 'put', record: product('1', i) });
  await new Promise((done) => setTimeout(done, 120));
  await shop.sync.close();
  await reading;
  assert.equal(text.split('event: changed').length - 1, 2);
});

test('it works behind Express, with and without a body that was read before', async () => {
  const { sync } = await openShop();
  const handler = nodeHandler(sync);
  const server = createServer(async (request, response) => {
    // As Express does for a router at `/sync`.
    const full = request.url!;
    if (full.startsWith('/sync/')) {
      Object.assign(request, { originalUrl: full, url: full.slice(5) });
    }
    if (request.headers['x-parsed']) {
      let text = '';
      for await (const part of request.setEncoding('utf8')) text += part;
      Object.assign(request, { body: JSON.parse(text) });
    }
    handler(request, response, () => response.writeHead(418).end());
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  try {
    const address = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    const send = (id: string, headers = {}) =>
      fetch(`${address}/sync/v1/push`, {
        method: 'POST',
        headers: { authorization: 'Bearer anna', 'content-type': 'application/json', ...headers },
        body: JSON.stringify({ writes: [sell(id)] }),
      }).then((response) => response.json() as any);
    assert.equal((await send('w-1')).results[0].status, 'applied');
    assert.equal((await send('w-2', { 'x-parsed': 'yes' })).results[0].status, 'applied');
    assert.equal((await fetch(`${address}/other`)).status, 418);
  } finally {
    server.close();
  }
});

test('mistakes in the setup are found at the start', () => {
  const options = {
    store: new MemoryStore(),
    authenticate: () => null,
    feeds: { a: { collections: ['x'] } },
    operations: {},
  };
  assert.ok(new SyncServer(options));
  assert.throws(() => new SyncServer({ ...options, receiptDays: 29 }), RangeError);
  assert.throws(() => new SyncServer({ ...options, maxBytes: 1000 }), RangeError);
  const twice = { a: { collections: ['x'] }, b: { collections: ['x'] } };
  assert.throws(() => new SyncServer({ ...options, feeds: twice }), TypeError);
});

test('a collection that no feed has cannot be changed', async () => {
  const { sync } = await openShop();
  await assert.rejects(sync.change('1', (changes) => changes.put('prodcts', '1', {})), TypeError);
});

test('recordEdits checks a record before it is saved', async () => {
  const sync = new SyncServer({
    store: new MemoryStore(),
    authenticate: () => ({ partition: 'p', principal: 'a' }),
    feeds: { all: { collections: ['notes'] } },
    operations: {
      edit: recordEdits({
        collection: 'notes',
        fields: ['text'],
        check(value, before, write) {
          if (value.text === '') write.refuse('empty');
          return { ...value, edits: ((before?.edits as number) ?? 0) + 1 };
        },
      }),
    },
  });
  const edit = (id: string, kind: string, text: string, revision: string | null) => ({
    id,
    operations: [{ name: 'edit', version: 1, input: { kind, id: 'n', fields: { text } } }],
    bases: [{ collection: 'notes', id: 'n', revision }],
  });
  const results = await push(sync, [
    edit('1', 'create', 'a', null),
    edit('2', 'change', '', '1'),
    edit('3', 'change', 'b', '1'),
  ]);
  assert.deepEqual(results.map((result) => result.code ?? result.records[0].value), [
    { id: 'n', text: 'a', edits: 1 },
    'empty',
    { id: 'n', text: 'b', edits: 2 },
  ]);
});
