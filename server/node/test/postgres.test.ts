import assert from 'node:assert/strict';
import { after, before, describe, test } from 'node:test';
import type pg from 'pg';
import type { Session } from '../src/index.ts';
import { SyncServer } from '../src/index.ts';
import { PostgresStore } from '../src/postgres.ts';
import { databaseUrl, openDatabase } from './support/postgres.ts';
import { product, pull, pullAll, push, sell } from './support/requests.ts';
import type { Page } from './support/requests.ts';
import { Shop } from './support/shop.ts';

describe('PostgreSQL', { skip: !databaseUrl }, () => {
  let database: Awaited<ReturnType<typeof openDatabase>>;
  before(async () => void (database = await openDatabase()));
  after(() => database.close());

  /** Users of their own, so that the tests do not see each other's records. */
  function openNotes(
    partition: string,
    run: (input: any, db: pg.PoolClient, refuse: (code: string) => never) => Promise<void>,
    store: PostgresStore<pg.PoolClient> = database.store,
  ) {
    const errors: unknown[] = [];
    const sync = new SyncServer<Session, pg.PoolClient>({
      store,
      authenticate: () => ({ partition, principal: 'a' }),
      feeds: { shop: { collections: ['notes'] } },
      operations: {
        note: {
          parse: (input) => input,
          async run(input, write) {
            write.put('notes', write.id, input);
            await run(input, write.db, (code) => write.refuse(code));
          },
        },
      },
      onError: (error) => errors.push(error),
    });
    return { sync, errors };
  }
  const note = (id: string, input = {}) => ({
    id,
    operations: [{ name: 'note', version: 1, input }],
  });

  test('a write that arrives many times at once, on two servers, happens once', async () => {
    const other = database.connect();
    try {
      const servers = [new Shop(database.store), new Shop(new PostgresStore(other))];
      await servers[0]!.do({ do: 'put', record: product('1', 100) });
      const answers = await Promise.all(
        Array.from({ length: 20 }, (_, i) => push(servers[i % 2]!.sync, [sell('same', 3)])),
      );
      for (const answer of answers) assert.deepEqual(answer, answers[0]);
      const records = await pullAll(servers[0]!.sync);
      assert.equal(records.find((record) => record.id === '1')?.value?.stock, 97);
    } finally {
      await other.end();
    }
  });

  test('a reader never skips a change, while many write at the same time', async () => {
    const shop = new Shop(database.store);
    const user = 'carl';
    await shop.do({ do: 'put', shop: '2', record: product('1', 1000) });
    let page = (await pull(shop.sync, undefined, 500, user)).body as Page;
    const seen = new Map<string, number>();
    const take = () => {
      for (const { id, revision } of page.records) seen.set(id, Number(revision));
    };
    take();
    let isWriting = true;
    const writers = Promise.all(
      Array.from({ length: 6 }, async (_, writer) => {
        for (let i = 0; i < 25; i++) await push(shop.sync, [sell(`${writer}-${i}`)], user);
      }),
    ).then(() => (isWriting = false));
    while (isWriting || page.hasMore) {
      page = (await pull(shop.sync, page.cursor, 3, user)).body as Page;
      take();
    }
    await writers;
    do {
      page = (await pull(shop.sync, page.cursor, 500, user)).body as Page;
      take();
    } while (page.hasMore);
    assert.equal(seen.size, 151);
    assert.equal(seen.get('1'), 151);
  });

  test("the app's own tables change together with the records, or not at all", async () => {
    await database.pool.query('CREATE TABLE audit (text text NOT NULL)');
    const { sync } = openNotes('own tables', async ({ text }, db, refuse) => {
      await db.query('INSERT INTO audit VALUES ($1)', [text]);
      if (text === 'no') refuse('no');
      if (text === 'bug') throw new Error('Bug');
    });
    const results = await push(sync, [
      note('1', { text: 'yes' }),
      note('2', { text: 'no' }),
      note('3', { text: 'bug' }),
      note('4', { text: null }),
      note('5', { text: 'also' }),
    ]);
    assert.deepEqual(
      results.map((result) => result.status),
      ['applied', 'rejected', 'retry', 'retry', 'applied'],
    );
    const { rows } = await database.pool.query('SELECT text FROM audit');
    assert.deepEqual(rows.map((row) => row.text), ['yes', 'also']);
    assert.deepEqual((await pullAll(sync)).map((record) => record.id), ['1', '5']);
  });

  test('an error of the database that the app ignores does not lose the write', async () => {
    let isBroken = true;
    const { sync } = openNotes('ignored', async (_, db) => {
      if (isBroken) await db.query('SELECT 1 / 0').catch(() => {});
    });
    assert.equal((await push(sync, [note('1')]))[0].status, 'retry');
    assert.equal((await pullAll(sync)).length, 0);
    isBroken = false;
    assert.equal((await push(sync, [note('1')]))[0].status, 'applied');
  });

  for (const isSaved of [true, false]) {
    test(`a connection lost ${isSaved ? 'after' : 'before'} the commit is not guessed`, async () => {
      let isArmed = true;
      const store = new PostgresStore<pg.PoolClient>({
        async connect() {
          const client = await database.pool.connect();
          const query = client.query.bind(client) as (...values: unknown[]) => Promise<any>;
          const own = Object.create(client, {
            query: {
              value: async (text: string, values?: unknown[]) => {
                if (text !== 'COMMIT' || !isArmed) return query(text, values);
                isArmed = false;
                if (isSaved) await query(text);
                const { rows } = await query('SELECT pg_backend_pid() AS pid');
                const gone = new Promise((done) => client.once('error', done));
                await database.pool.query('SELECT pg_terminate_backend($1)', [rows[0].pid]);
                await gone;
                return query(text);
              },
            },
          });
          return own;
        },
      });
      const { sync, errors } = openNotes(`lost ${isSaved}`, async () => {}, store);
      // The first commit creates the partition's row when reading.
      isArmed = false;
      await pull(sync);
      isArmed = true;
      const first = await push(sync, [note('1', { a: 1 })]);
      assert.deepEqual(first, [{ id: '1', status: 'unknown' }]);
      assert.equal(errors.length, 1);
      const [again] = await push(sync, [note('1', { a: 1 })]);
      assert.equal(again.status, 'applied');
      assert.equal(again.records[0].revision, '1');
    });
  }

  test('a server of PostgreSQL that ends during the commit is not guessed', async () => {
    // The commit waits for this lock, so that the connection can be ended then.
    await database.pool.query(`
      CREATE TABLE slow (id int);
      CREATE FUNCTION wait() RETURNS trigger LANGUAGE plpgsql AS
        $$ BEGIN PERFORM pg_advisory_xact_lock(7); RETURN NULL; END $$;
      CREATE CONSTRAINT TRIGGER slow AFTER INSERT ON slow
        DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION wait();`);
    const holder = await database.pool.connect();
    try {
      await holder.query('SELECT pg_advisory_lock(7)');
      let pid = 0;
      const { sync } = openNotes('ended', async (_, db) => {
        await db.query('INSERT INTO slow VALUES (1)');
        ({ pid } = (await db.query('SELECT pg_backend_pid() AS pid')).rows[0]);
      });
      const pushed = push(sync, [note('1')]);
      const isWaiting = async () =>
        (await holder.query("SELECT 1 FROM pg_locks WHERE pid = $1 AND locktype = 'advisory' AND NOT granted", [pid]))
          .rows.length > 0;
      while (!(await isWaiting()));
      await holder.query('SELECT pg_terminate_backend($1)', [pid]);
      assert.deepEqual(await pushed, [{ id: '1', status: 'unknown' }]);
    } finally {
      await holder.query('SELECT pg_advisory_unlock(7)');
      holder.release();
    }
  });

  test('a hint reaches a device on another server, also after a lost connection', async () => {
    const pools = [database.connect(database.name), database.connect()] as const;
    // Other tests use the same database, so this needs a partition of its own.
    const [one, two] = pools.map((pool) =>
      openNotes('hints', async () => {}, new PostgresStore<pg.PoolClient>(pool)),
    ) as [ReturnType<typeof openNotes>, ReturnType<typeof openNotes>];
    try {
      const response = await one.sync.handle(
        new Request('http://test/sync/v1/subscribe?feed=shop'),
      );
      const reader = response!.body!.pipeThrough(new TextDecoderStream()).getReader();
      const next = async () => (await reader.read()).value!;
      assert.match(await next(), /ready/);
      await push(two.sync, [note('1')]);
      assert.match(await next(), /changed/);
      const { rows } = await pools[0].query(
        `SELECT pg_terminate_backend(pid) FROM pg_stat_activity
         WHERE query = 'LISTEN headwater' AND application_name = $1`,
        [database.name],
      );
      assert.equal(rows.length, 1);
      // Something may have changed before it listens again, so a hint comes.
      assert.match(await next(), /changed/);
      await push(two.sync, [note('2')]);
      assert.match(await next(), /changed/);
    } finally {
      await one.sync.close();
      for (const pool of pools) await pool.end();
    }
  });

  test('a page is complete, even if old changes are dropped while it is read', async () => {
    const { sync } = openNotes('pruned', async () => {});
    await push(sync, [note('1'), note('2')]);
    const page = await database.store.read('pruned', async (reader) => {
      const { oldest } = await reader.state();
      assert.equal(oldest, 0);
      await database.pool.query(
        `DELETE FROM headwater_changes WHERE partition = 'pruned'`,
      );
      return reader.changes(['notes'], oldest, 10, 'a');
    });
    assert.equal(page.records.length, 2);
  });

  test('an ignored error in a change by the server is reported', async () => {
    const { sync } = openNotes('server change', async () => {});
    await assert.rejects(
      sync.change('server change', async ({ db }) => {
        await db.query('SELECT 1 / 0').catch(() => {});
      }),
    );
  });

  test('after a restored backup, everyone reads again and takes the older data', async () => {
    const { sync } = openNotes('restored', async () => {});
    await push(sync, [note('1', { a: 1 })]);
    const page = (await pull(sync)).body as Page;
    await database.store.resetAfterRestore();
    assert.equal((await pull(sync, page.cursor)).status, 410);
    const [record] = await pullAll(sync);
    assert.ok(Number(record!.revision) > 1000);
  });

  test('tables can be created by several servers at once', async () => {
    await Promise.all(Array.from({ length: 5 }, () => database.store.createTables()));
  });
});
