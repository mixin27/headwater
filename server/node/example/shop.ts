import { createServer } from 'node:http';
import type { Operation, Session } from '../src/index.ts';
import { nodeHandler, recordEdits, SyncServer } from '../src/index.ts';
import { MemoryStore } from '../src/memory.ts';

// A small shop that keeps its data in memory. In an app, import from
// 'headwater-server', use a PostgresStore, and check a real token.

// #region sell
const sell: Operation<Session, undefined, { product: string; count: number }> = {
  parse({ product, count }) {
    if (typeof product !== 'string' || !Number.isInteger(count) || (count as number) < 1) {
      throw new TypeError('This is not a sale.');
    }
    return { product, count: count as number };
  },
  async run({ product, count }, write) {
    const value = await write.get('products', product);
    if (!value) return write.refuse('no_product');
    const stock = (value.stock as number) - count;
    if (stock < 0) write.refuse('sold_out');
    write.put('products', product, { ...value, stock });
  },
};
// #endregion

// #region server
const sync = new SyncServer<Session, undefined>({
  store: new MemoryStore(),
  authenticate(request) {
    // Everyone who gives a name may sell here.
    const name = /^Bearer (\w+)$/.exec(request.headers.get('authorization') ?? '')?.[1];
    return name ? { partition: 'shop 1', principal: name } : null;
  },
  feeds: { shop: { collections: ['products'] } },
  operations: {
    sell,
    'products.edit': recordEdits({ collection: 'products', fields: ['name', 'stock'] }),
  },
});
// #endregion

await sync.change('shop 1', (changes) => {
  changes.put('products', '1', { id: '1', name: 'Tea', stock: 10 });
  changes.put('products', '2', { id: '2', name: 'Cake', stock: 4 });
});

// #region listen
createServer(nodeHandler(sync)).listen(8080, '127.0.0.1', () => {
  console.log('The shop is open at http://localhost:8080/sync');
});
// #endregion
