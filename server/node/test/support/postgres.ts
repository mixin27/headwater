import { randomUUID } from 'node:crypto';
import pg from 'pg';
import { PostgresStore } from '../../src/postgres.ts';

/** The database to test with. Its user must be able to create schemas. */
export const databaseUrl = process.env.HEADWATER_TEST_DATABASE;

/** Opens an empty schema of its own, so that tests can run at the same time. */
export async function openSchema(schema = `headwater_${randomUUID().replaceAll('-', '')}`) {
  const admin = new pg.Client({ connectionString: databaseUrl });
  await admin.connect();
  await admin.query(`CREATE SCHEMA IF NOT EXISTS ${schema}`);
  await admin.end();
  const connect = (name = 'headwater') => {
    const pool = new pg.Pool({
      connectionString: databaseUrl,
      options: `-c search_path=${schema}`,
      application_name: name,
      max: 8,
    });
    pool.on('error', () => {});
    return pool;
  };
  const pool = connect();
  const store = new PostgresStore<pg.PoolClient>(pool);
  await store.createTables();
  return {
    schema,
    pool,
    store,
    connect,
    async close() {
      await pool.query(`DROP SCHEMA ${schema} CASCADE`);
      await pool.end();
    },
  };
}
