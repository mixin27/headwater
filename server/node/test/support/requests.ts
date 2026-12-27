import type { JsonObject } from '../../src/index.ts';

type Server = { handle(request: Request): Promise<Response | null> };
export type Page = {
  records: { collection: string; id: string; revision: string; value?: JsonObject; writes?: string[] }[];
  cursor: string;
  hasMore: boolean;
};

export async function call(
  server: Server,
  path: string,
  { as = 'anna', body, headers }: { as?: string; body?: string; headers?: Record<string, string> } = {},
): Promise<{ status: number; body: any }> {
  const response = await server.handle(
    new Request(`http://test/sync/v1/${path}`, {
      headers: { authorization: `Bearer ${as}`, 'content-type': 'application/json', ...headers },
      ...(body !== undefined && { method: 'POST', body }),
    }),
  );
  return { status: response!.status, body: await response!.json() };
}

export const push = async (server: Server, writes: unknown[], as = 'anna') =>
  (await call(server, 'push', { as, body: JSON.stringify({ writes }) })).body.results as any[];

export const pull = async (server: Server, cursor?: string, limit = 500, as = 'anna') =>
  call(server, `pull?feed=shop&limit=${limit}${cursor ? `&cursor=${cursor}` : ''}`, { as });

/** Reads to the end. */
export async function pullAll(server: Server, as = 'anna'): Promise<Page['records']> {
  const records: Page['records'] = [];
  let page: Page | undefined;
  do {
    page = (await pull(server, page?.cursor, 500, as)).body as Page;
    records.push(...page.records);
  } while (page.hasMore);
  return records;
}

export const sell = (id: string, count = 1, product = '1') => ({
  id,
  operations: [{ name: 'sell', version: 1, input: { id: `s-${id}`, product, count } }],
  bases: [],
});

export const product = (id: string, stock: number) => ({
  collection: 'products',
  id,
  value: { id, name: `Product ${id}`, price: 100, stock, cost: 60 },
});
