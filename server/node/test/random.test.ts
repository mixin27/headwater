import assert from 'node:assert/strict';
import { describe, test } from 'node:test';
import type { JsonObject } from '../src/index.ts';
import { MemoryStore } from '../src/memory.ts';
import type { SyncStore } from '../src/store.ts';
import { databaseUrl, openDatabase } from './support/postgres.ts';
import type { Page } from './support/requests.ts';
import { product, pull, pullAll, push, sell } from './support/requests.ts';
import { Shop } from './support/shop.ts';

function randomOf(seed: number): (below: number) => number {
  let state = seed + 1;
  return (below) => {
    state = Math.imul(state ^ (state >>> 15), 0x2c1b3c6d) + 0x9e3779b9;
    state = Math.imul(state ^ (state >>> 12), 0x297a2d39);
    return ((state ^ (state >>> 15)) >>> 0) % below;
  };
}

/**
 * Two devices read in pages of random size while records change, old changes are
 * dropped and writes come again. In the end each has exactly what the server has.
 */
async function run(seed: number, store: SyncStore<unknown>): Promise<void> {
  const random = randomOf(seed);
  const shop = new Shop(store);
  const answers = new Map<string, unknown>();
  const devices = ['anna', 'anna'].map(() => ({
    records: new Map<string, { revision: number; value?: JsonObject | undefined }>(),
    cursor: undefined as string | undefined,
    isStarting: true,
    isDone: false,
    named: new Set<string>(),
  }));
  const read = async (device: (typeof devices)[number]) => {
    const { status, body } = await pull(shop.sync, device.cursor, 1 + random(4));
    if (status === 410) {
      Object.assign(device, { cursor: undefined, isStarting: true, isDone: false });
      device.records.clear();
      return;
    }
    const page = body as Page;
    assert.ok(!page.hasMore || page.cursor !== device.cursor, 'The cursor must move on.');
    for (const { collection, id, revision, value, writes } of page.records) {
      const key = `${collection} ${id}`;
      const known = device.records.get(key);
      assert.ok(Number(revision) >= (known?.revision ?? 0), 'A revision went down.');
      device.records.set(key, { revision: Number(revision), value });
      for (const write of writes ?? []) device.named.add(write);
    }
    device.cursor = page.cursor;
    device.isDone = !page.hasMore;
  };
  for (let i = 0; i < 60; i++) {
    const id = `${random(4)}`;
    switch (random(8)) {
      case 0:
      case 1:
        await shop.do({ do: 'put', record: product(id, random(20)) });
        break;
      case 2:
        await shop.do({ do: 'remove', record: { collection: 'products', id } });
        break;
      case 3:
      case 4: {
        const write = `w-${random(15)}`;
        const [answer] = await push(shop.sync, [sell(write, 1 + (write.length % 3), id)]);
        const known = answers.get(write);
        // The same ID can come for another product here, and is then refused.
        if (answer.code === 'id_reused') assert.ok(known);
        else if (known) assert.deepEqual(answer, known);
        else answers.set(write, answer);
        break;
      }
      case 5:
        if (random(4) === 0) await shop.do({ do: 'forget' });
        break;
      default:
        await read(devices[random(2)]!);
    }
  }
  const truth = (await pullAll(shop.sync)).map(({ collection, id, revision, value }) => [
    `${collection} ${id}`,
    { revision: Number(revision), value },
  ]);
  for (const device of devices) {
    do await read(device);
    while (!device.isDone);
    const present = [...device.records].filter(([, { value }]) => value);
    assert.deepEqual(new Map(present as []), new Map(truth as []));
  }
}

const seeds = Array.from({ length: 300 }, (_, seed) => seed);

test('devices end up with the data of the server, in memory', async () => {
  for (const seed of seeds) {
    await run(seed, new MemoryStore()).catch((error) => {
      throw new Error(`Seed ${seed}`, { cause: error });
    });
  }
});

describe('PostgreSQL', { concurrency: 4, skip: !databaseUrl }, () => {
  for (const part of [0, 1, 2, 3]) {
    test(`devices end up with the data of the server, part ${part}`, async () => {
      const database = await openDatabase();
      try {
        for (const seed of seeds.slice(part * 10, part * 10 + 10)) {
          await database.pool.query(
            'TRUNCATE headwater_partitions, headwater_records, headwater_changes, headwater_receipts',
          );
          await run(seed, database.store).catch((error) => {
            throw new Error(`Seed ${seed}`, { cause: error });
          });
        }
      } finally {
        await database.close();
      }
    });
  }
});
