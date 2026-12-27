import { randomUUID } from 'node:crypto';
import pg from 'pg';
import { PostgresStore } from '../../src/postgres.ts';

/** The server to test with. Its user must be able to create databases. */
export const databaseUrl = process.env.HEADWATER_TEST_DATABASE;

async function administer(sql: string): Promise<void> {
  const admin = new pg.Client({ connectionString: databaseUrl });
  await admin.connect();
  try {
    await admin.query(sql);
  } finally {
    await admin.end();
  }
}

/**
 * Opens a database of its own, so that tests can run at the same time. A schema
 * is not enough, because all schemas of a database hear the same hints.
 */
export async function openDatabase(name = `headwater_${randomUUID().replaceAll('-', '')}`) {
  await administer(`CREATE DATABASE ${name}`).catch((error) => {
    // It exists already if this process replaces one that was killed.
    if (error.code !== '42P04') throw error;
  });
  const url = new URL(databaseUrl!);
  url.pathname = `/${name}`;
  const connect = (application = 'headwater') => {
    const pool = new pg.Pool({ connectionString: `${url}`, application_name: application, max: 8 });
    pool.on('error', () => {});
    return pool;
  };
  const pool = connect();
  const store = new PostgresStore<pg.PoolClient>(pool);
  await store.createTables();
  return {
    name,
    pool,
    store,
    connect,
    async close() {
      await pool.end();
      await administer(`DROP DATABASE ${name} WITH (FORCE)`);
    },
  };
}
