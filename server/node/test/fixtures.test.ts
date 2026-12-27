import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { describe, test } from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import { nodeHandler } from '../src/index.ts';
import { MemoryStore } from '../src/memory.ts';
import type { SyncStore } from '../src/store.ts';
import { databaseUrl, openDatabase } from './support/postgres.ts';
import type { Change } from './support/shop.ts';
import { Shop } from './support/shop.ts';
import { EventReader } from './support/events.ts';

type Step = Partial<Change> & {
  as?: string;
  request?: {
    method: string;
    path: string;
    query?: Record<string, unknown>;
    headers?: Record<string, string>;
    body?: unknown;
    text?: string;
  };
  response?: { status: number; body: unknown };
  listen?: { feeds: string[] };
  events?: { event: string; data: unknown }[];
};

const protocol = new URL('../../../protocol/v1/', import.meta.url);
const ajv = new Ajv2020({ strict: false });
const schema = JSON.parse(readFileSync(new URL('schema.json', protocol), 'utf8'));
ajv.addSchema(schema);

function checkSchema(name: string, value: unknown): void {
  const validate = ajv.getSchema(`${schema.$id}#/$defs/${name}`)!;
  assert.ok(validate(value), `${name}: ${ajv.errorsText(validate.errors)}`);
}

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

/** Puts saved texts in place of `$use`. */
function fill(value: unknown, saved: Map<string, string>): unknown {
  if (Array.isArray(value)) return value.map((each) => fill(each, saved));
  if (!isObject(value)) return value;
  if ('$use' in value) return saved.get(value.$use as string);
  return Object.fromEntries(Object.entries(value).map(([key, each]) => [key, fill(each, saved)]));
}

/** Replaces what the fixture leaves open with what the server sent. */
function settle(expected: unknown, actual: unknown, saved: Map<string, string>): unknown {
  if (Array.isArray(expected)) {
    const others = Array.isArray(actual) ? actual : [];
    return expected.map((each, i) => settle(each, others[i], saved));
  }
  if (!isObject(expected)) return expected;
  if ('$any' in expected) {
    assert.equal(typeof actual, expected.$any);
    return actual;
  }
  if ('$save' in expected) {
    assert.ok(typeof actual === 'string' && actual !== '');
    saved.set(expected.$save as string, actual);
    return actual;
  }
  if ('$use' in expected) return saved.get(expected.$use as string);
  const other = isObject(actual) ? actual : {};
  return Object.fromEntries(
    Object.entries(expected).map(([key, each]) => [key, settle(each, other[key], saved)]),
  );
}

/** Sorts what has no order. */
function sorted(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(sorted);
  if (!isObject(value)) return value;
  return Object.fromEntries(
    Object.entries(value).map(([key, each]) => {
      if (key === 'writes' && Array.isArray(each) && typeof each[0] === 'string') {
        return [key, each.toSorted()];
      }
      if (key !== 'records' || !Array.isArray(each)) return [key, sorted(each)];
      const name = (record: Record<string, unknown>) => `${record.collection} ${record.id}`;
      return [key, each.toSorted((a, b) => (name(a) < name(b) ? -1 : 1))];
    }),
  );
}

async function follow(steps: Step[], seed: Change['record'][], store: SyncStore<unknown>): Promise<void> {
  const shop = new Shop(store);
  const server = createServer((request, response) => nodeHandler(shop.sync)(request, response));
  await new Promise<void>((done) => server.listen(0, '127.0.0.1', done));
  const address = `http://127.0.0.1:${(server.address() as AddressInfo).port}/sync`;
  const saved = new Map<string, string>();
  let events: EventReader | undefined;
  const sign = (as?: string): Record<string, string> =>
    as ? { authorization: `Bearer ${as}` } : {};
  try {
    for (const record of seed) await shop.do({ do: 'put', record: record! });
    for (const [i, step] of steps.entries()) {
      const where = `step ${i + 1}`;
      if (step.do) {
        await shop.do(step as Change);
      } else if (step.listen) {
        const query = step.listen.feeds.map((feed) => `feed=${feed}`).join('&');
        events = await EventReader.open(`${address}/v1/subscribe?${query}`, sign(step.as));
      } else if (step.events) {
        for (const expected of step.events) {
          const event = await events!.next();
          assert.deepEqual(event, expected, where);
          if (event.event === 'changed') checkSchema('changedEvent', event.data);
        }
      } else {
        const { method, path, query = {}, headers, body, text } = step.request!;
        const url = new URL(address + path);
        for (const [name, value] of Object.entries(query)) {
          url.searchParams.set(name, fill(value, saved) as string);
        }
        const content = text ?? (body === undefined ? undefined : JSON.stringify(fill(body, saved)));
        const response = await fetch(url, {
          method,
          headers: {
            ...sign(step.as),
            ...(content !== undefined && { 'content-type': 'application/json' }),
            ...headers,
          },
          ...(content !== undefined && { body: content }),
        });
        const actual = (await response.json()) as Record<string, unknown>;
        assert.equal(response.status, step.response!.status, `${where}: ${JSON.stringify(actual)}`);
        assert.equal(response.headers.get('cache-control'), 'no-store', where);
        const wanted = sorted(step.response!.body);
        const got = sorted(actual);
        assert.deepEqual(got, settle(wanted, got, saved), where);
        const kind = path.split('/').at(-1);
        checkSchema(response.ok ? `${kind}Response` : 'errorResponse', actual);
      }
    }
  } finally {
    await events?.close();
    await shop.sync.close();
    server.closeAllConnections();
    await new Promise((done) => server.close(done));
  }
}

const directory = new URL('fixtures/', protocol);
const fixtures = readdirSync(directory).map((file) => ({
  name: file.replace('.json', ''),
  ...JSON.parse(readFileSync(new URL(file, directory), 'utf8')),
}));

describe('fixtures in memory', { concurrency: true }, () => {
  for (const { name, seed, steps } of fixtures) {
    test(name, () => follow(steps, seed, new MemoryStore()));
  }
});

describe('fixtures in PostgreSQL', { concurrency: 4, skip: !databaseUrl }, () => {
  for (const { name, seed, steps } of fixtures) {
    test(name, async () => {
      const database = await openDatabase();
      try {
        await follow(steps, seed, database.store);
      } finally {
        await database.close();
      }
    });
  }
});

test('the requests of the fixtures follow the schema', () => {
  assert.ok(fixtures.length >= 18);
  for (const { name, steps } of fixtures) {
    // These two send requests that are wrong on purpose.
    if (name === 'requests' || name === 'push-mixed') continue;
    for (const { request } of steps as Step[]) {
      if (request?.body) checkSchema('pushRequest', request.body);
    }
  }
});
