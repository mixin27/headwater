import type { ChangePage, StoreReader, StoreWriter, SyncStore } from './store.ts';
import { revisionStep, UnknownOutcome } from './store.ts';
import type { JsonObject, Receipt, StoredRecord } from './types.ts';

/** The part of a client of the package `pg` that is used. */
export interface PostgresClient {
  query(text: string, values?: any[]): Promise<{ rows: any[]; command: string }>;
  on(event: string, listener: (value: any) => void): unknown;
  removeListener(event: string, listener: (value: any) => void): unknown;
  release(error?: Error | boolean): void;
}

/** A pool of the package `pg`. */
export interface PostgresPool<C extends PostgresClient> {
  connect(): Promise<C>;
}

/**
 * The tables, for your own migrations. {@link PostgresStore.createTables} runs
 * the same text, which changes nothing if they exist.
 */
export const postgresTables = `
CREATE TABLE IF NOT EXISTS headwater_partitions (
  partition text COLLATE "C" PRIMARY KEY,
  epoch text NOT NULL DEFAULT gen_random_uuid()::text,
  position bigint NOT NULL DEFAULT 0,
  oldest bigint NOT NULL DEFAULT 0,
  floor bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS headwater_records (
  partition text COLLATE "C" NOT NULL,
  collection text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  revision bigint NOT NULL,
  position bigint NOT NULL,
  value json,
  PRIMARY KEY (partition, collection, id)
);
CREATE INDEX IF NOT EXISTS headwater_records_removed
  ON headwater_records (partition, position) WHERE value IS NULL;
CREATE TABLE IF NOT EXISTS headwater_changes (
  partition text COLLATE "C" NOT NULL,
  position bigint NOT NULL,
  collection text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  principal text COLLATE "C",
  write_id text COLLATE "C",
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (partition, position, collection, id)
);
CREATE INDEX IF NOT EXISTS headwater_changes_record
  ON headwater_changes (partition, collection, id, position);
CREATE TABLE IF NOT EXISTS headwater_receipts (
  partition text COLLATE "C" NOT NULL,
  principal text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  digest text NOT NULL,
  receipt json NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (partition, principal, id)
);
CREATE INDEX IF NOT EXISTS headwater_receipts_created
  ON headwater_receipts (created_at);
`;

const channel = 'headwater';

type Row = { collection: string; id: string; revision: string; value: JsonObject | null };

const toRecord = ({ collection, id, revision, value }: Row): StoredRecord => ({
  collection,
  id,
  revision: Number(revision),
  value,
});

/**
 * Saves records, changes and receipts in PostgreSQL 13 or later.
 *
 * Writes of one partition run one after the other, on all servers together. So
 * their changes become visible in the order of their positions, and a write that
 * arrives twice at the same time is applied once.
 */
export class PostgresStore<C extends PostgresClient> implements SyncStore<C> {
  readonly #pool: PostgresPool<C>;

  constructor(pool: PostgresPool<C>) {
    this.#pool = pool;
  }

  /** Creates the tables that are missing. */
  async createTables(): Promise<void> {
    await this.#transaction('BEGIN', async (client) => {
      // Two servers that start together would otherwise get in each other's way.
      await client.query("SELECT pg_advisory_xact_lock(hashtext('headwater'))");
      await client.query(postgresTables);
    });
  }

  async read<T>(partition: string, work: (reader: StoreReader) => Promise<T>): Promise<T> {
    const attempt = () =>
      this.#transaction('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY', async (client) => {
        const { rows } = await client.query(
          'SELECT epoch, position, oldest FROM headwater_partitions WHERE partition = $1',
          [partition],
        );
        return rows[0] ? { value: await work(this.#reader(client, partition, rows[0])) } : null;
      });
    let result = await attempt();
    if (!result) {
      await this.#transaction('BEGIN', (client) => this.#create(client, partition));
      result = await attempt();
    }
    return result!.value;
  }

  #reader(
    client: C,
    partition: string,
    row: { epoch: string; position: string; oldest: string },
  ): StoreReader {
    const last = Number(row.position);
    return {
      state: async () => ({ epoch: row.epoch, position: last, oldest: Number(row.oldest) }),
      async existing(collections, after, limit) {
        const { rows } = await client.query(
          `SELECT collection, id, revision, value FROM headwater_records
           WHERE partition = $1 AND collection = ANY($2) AND value IS NOT NULL
             AND ($3::text IS NULL OR (collection, id) > ($3::text, $4::text))
           ORDER BY collection, id LIMIT $5`,
          [partition, collections, after?.[0] ?? null, after?.[1] ?? null, limit],
        );
        return rows.map(toRecord);
      },
      async changes(collections, position, limit, principal): Promise<ChangePage> {
        const { rows: log } = await client.query(
          `SELECT position FROM headwater_changes
           WHERE partition = $1 AND position > $2 AND collection = ANY($3)
           ORDER BY position LIMIT $4`,
          [partition, position, collections, limit + 1],
        );
        const positions = log.map((entry) => Number(entry.position));
        const next = positions[limit];
        const end =
          next === undefined ? last : (positions.findLast((each) => each < next) ?? next);
        const { rows } = await client.query(
          `SELECT r.collection, r.id, r.revision, r.value, ARRAY(
             SELECT DISTINCT c.write_id FROM headwater_changes c
             WHERE c.partition = $1 AND c.collection = r.collection AND c.id = r.id
               AND c.position > $2 AND c.principal = $5
           ) AS writes
           FROM headwater_records r
           WHERE r.partition = $1 AND (r.collection, r.id) IN (
             SELECT collection, id FROM headwater_changes
             WHERE partition = $1 AND position > $2 AND position <= $3
               AND collection = ANY($4)
           )`,
          [partition, position, end, collections, principal],
        );
        let hasMore = next !== undefined && next > end;
        if (next === end) {
          const { rows: more } = await client.query(
            `SELECT 1 FROM headwater_changes
             WHERE partition = $1 AND position > $2 AND collection = ANY($3) LIMIT 1`,
            [partition, end, collections],
          );
          hasMore = more.length > 0;
        }
        return {
          records: rows.map((each) => ({ ...toRecord(each), writes: each.writes })),
          position: end,
          hasMore,
        };
      },
    };
  }

  write<T>(partition: string, work: (writer: StoreWriter<C>) => Promise<T>): Promise<T> {
    return this.#transaction('BEGIN', async (client) => {
      await client.query("SET LOCAL lock_timeout = '10s'");
      const state = await this.#lock(client, partition);
      return work(this.#writer(client, partition, state));
    });
  }

  async #create(client: C, partition: string): Promise<void> {
    await client.query(
      'INSERT INTO headwater_partitions (partition) VALUES ($1) ON CONFLICT DO NOTHING',
      [partition],
    );
  }

  /** Waits until no one else writes to the partition. */
  async #lock(client: C, partition: string): Promise<{ position: number; floor: number }> {
    const lock = () =>
      client.query(
        'SELECT position, floor FROM headwater_partitions WHERE partition = $1 FOR UPDATE',
        [partition],
      );
    let { rows } = await lock();
    if (!rows[0]) {
      await this.#create(client, partition);
      ({ rows } = await lock());
    }
    return { position: Number(rows[0].position), floor: Number(rows[0].floor) };
  }

  #writer(
    client: C,
    partition: string,
    state: { position: number; floor: number },
  ): StoreWriter<C> {
    const find = async (collection: string, id: string) => {
      const { rows } = await client.query(
        `SELECT collection, id, revision, value FROM headwater_records
         WHERE partition = $1 AND collection = $2 AND id = $3`,
        [partition, collection, id],
      );
      return rows[0] ? toRecord(rows[0]) : null;
    };
    return {
      db: client,
      async receipt(principal, id) {
        const { rows } = await client.query(
          `SELECT digest, receipt FROM headwater_receipts
           WHERE partition = $1 AND principal = $2 AND id = $3`,
          [partition, principal, id],
        );
        return rows[0] ?? null;
      },
      async saveReceipt(principal, id, digest, receipt: Receipt) {
        await client.query(
          `INSERT INTO headwater_receipts (partition, principal, id, digest, receipt)
           VALUES ($1, $2, $3, $4, $5)`,
          [partition, principal, id, digest, JSON.stringify(receipt)],
        );
      },
      record: find,
      async attempt(work) {
        await client.query('SAVEPOINT headwater');
        try {
          const result = await work();
          await client.query('RELEASE SAVEPOINT headwater');
          return result;
        } catch (error) {
          await client.query('ROLLBACK TO SAVEPOINT headwater');
          throw error;
        }
      },
      async save(changes, source) {
        const { rows: known } = await client.query(
          `SELECT r.collection, r.id, r.revision FROM headwater_records r
           JOIN unnest($2::text[], $3::text[]) AS c (collection, id)
             ON r.collection = c.collection AND r.id = c.id
           WHERE r.partition = $1`,
          [partition, changes.map((c) => c.collection), changes.map((c) => c.id)],
        );
        const revisions = new Map(
          known.map((each) => [JSON.stringify([each.collection, each.id]), Number(each.revision)]),
        );
        const records = changes.map(({ collection, id, value }) => ({
          collection,
          id,
          revision: (revisions.get(JSON.stringify([collection, id])) ?? state.floor) + 1,
          value,
        }));
        state.position++;
        const columns = [
          partition,
          state.position,
          records.map((record) => record.collection),
          records.map((record) => record.id),
        ];
        await client.query(
          `INSERT INTO headwater_records (partition, position, collection, id, revision, value)
           SELECT $1, $2, c.collection, c.id, c.revision, c.value::json
           FROM unnest($3::text[], $4::text[], $5::bigint[], $6::text[])
             AS c (collection, id, revision, value)
           ON CONFLICT (partition, collection, id) DO UPDATE
             SET position = excluded.position, revision = excluded.revision, value = excluded.value`,
          [
            ...columns,
            records.map((record) => record.revision),
            records.map((record) => (record.value ? JSON.stringify(record.value) : null)),
          ],
        );
        await client.query(
          `INSERT INTO headwater_changes (partition, position, collection, id, principal, write_id)
           SELECT $1, $2, c.collection, c.id, $5, $6
           FROM unnest($3::text[], $4::text[]) AS c (collection, id)`,
          [...columns, source?.principal ?? null, source?.write ?? null],
        );
        await client.query('UPDATE headwater_partitions SET position = $2 WHERE partition = $1', [
          partition,
          state.position,
        ]);
        const collections = [...new Set(records.map((record) => record.collection))];
        // PostgreSQL allows 8,000 bytes. Without the names, everyone looks.
        const isShort = Buffer.byteLength(JSON.stringify([partition, collections])) < 7900;
        await client.query('SELECT pg_notify($1, $2)', [
          channel,
          JSON.stringify([partition, isShort ? collections : null]),
        ]);
        return records;
      },
    };
  }

  async #transaction<T>(begin: string, work: (client: C) => Promise<T>): Promise<T> {
    const client = await this.#pool.connect();
    let problem: Error | undefined;
    // Without a listener, a lost connection would end the process.
    const note = (error: Error) => void (problem = error);
    client.on('error', note);
    try {
      await client.query(begin);
      let result: T;
      try {
        result = await work(client);
      } catch (error) {
        await client.query('ROLLBACK').catch(note);
        throw error;
      }
      let command: string;
      try {
        ({ command } = await client.query('COMMIT'));
      } catch (error) {
        // This is PostgreSQL's own answer: nothing was saved.
        if (isDatabaseError(error)) throw error;
        problem = error as Error;
        throw new UnknownOutcome(error);
      }
      // This happens if an error of the database was caught and ignored.
      if (command === 'ROLLBACK') throw new Error('The database undid the transaction.');
      return result;
    } finally {
      client.removeListener('error', note);
      client.release(problem);
    }
  }

  async listen(
    onChange: (partition: string | null, collections: string[] | null) => void,
  ): Promise<() => Promise<void>> {
    let isStopped = false;
    let client: C | undefined;
    let timer: NodeJS.Timeout | undefined;
    const onNotification = (message: { channel: string; payload?: string }) => {
      if (message.channel !== channel || !message.payload) return;
      const [partition, collections] = JSON.parse(message.payload);
      onChange(partition, collections);
    };
    const onError = (error: Error) => {
      if (!client) return;
      const lost = client;
      client = undefined;
      lost.removeListener('notification', onNotification);
      lost.release(error);
      retry();
    };
    const connect = async () => {
      const next = await this.#pool.connect();
      next.on('error', onError);
      client = next;
      next.on('notification', onNotification);
      try {
        await next.query(`LISTEN ${channel}`);
      } catch (error) {
        // Otherwise the listener for errors has done this.
        if (client === next) {
          client = undefined;
          next.removeListener('notification', onNotification);
          next.release(error as Error);
        }
        throw error;
      }
      if (isStopped) await stop();
    };
    const retry = () => {
      if (isStopped) return;
      clearTimeout(timer);
      timer = setTimeout(() => {
        // What changed in between was not reported.
        connect().then(() => onChange(null, null), retry);
      }, 1000);
      timer.unref();
    };
    const stop = async () => {
      isStopped = true;
      clearTimeout(timer);
      // It cannot go back to the pool, because it still listens.
      client?.release(true);
      client = undefined;
    };
    await connect();
    return stop;
  }

  async prune(before: { changes: Date; receipts: Date }): Promise<void> {
    await this.#transaction('BEGIN', (client) =>
      client.query('DELETE FROM headwater_receipts WHERE created_at < $1', [before.receipts]),
    );
    for (const partition of await this.#names()) {
      await this.#transaction('BEGIN', async (client) => {
        await this.#lock(client, partition);
        const { rows } = await client.query(
          `SELECT max(position) AS cut FROM headwater_changes
           WHERE partition = $1 AND changed_at < $2`,
          [partition, before.changes],
        );
        if (rows[0].cut === null) return;
        const values = [partition, rows[0].cut];
        await client.query(
          'DELETE FROM headwater_changes WHERE partition = $1 AND position <= $2',
          values,
        );
        await client.query(
          `WITH gone AS (
             DELETE FROM headwater_records
             WHERE partition = $1 AND position <= $2 AND value IS NULL RETURNING revision
           )
           UPDATE headwater_partitions SET oldest = $2,
             floor = greatest(floor, (SELECT coalesce(max(revision), 0) FROM gone))
           WHERE partition = $1`,
          values,
        );
      });
    }
  }

  async resetAfterRestore(): Promise<void> {
    for (const partition of await this.#names()) {
      await this.#transaction('BEGIN', async (client) => {
        await this.#lock(client, partition);
        await client.query(
          `UPDATE headwater_partitions
           SET epoch = gen_random_uuid()::text, floor = floor + $2 WHERE partition = $1`,
          [partition, revisionStep],
        );
        await client.query(
          'UPDATE headwater_records SET revision = revision + $2 WHERE partition = $1',
          [partition, revisionStep],
        );
        await client.query('SELECT pg_notify($1, $2)', [channel, JSON.stringify([partition, null])]);
      });
    }
  }

  #names(): Promise<string[]> {
    return this.#transaction('BEGIN', async (client) => {
      const { rows } = await client.query('SELECT partition FROM headwater_partitions');
      return rows.map((row) => row.partition);
    });
  }
}

/**
 * Whether PostgreSQL refused a statement. FATAL means a lost connection, too. If
 * it speaks another language, the outcome counts as unknown, which is safe.
 */
function isDatabaseError(error: unknown): boolean {
  return error instanceof Error && 'severity' in error && error.severity === 'ERROR';
}
