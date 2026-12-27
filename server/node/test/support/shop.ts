import { randomUUID } from 'node:crypto';
import type { Changes, JsonObject, Operation, Session, SyncServerOptions } from '../../src/index.ts';
import { recordEdits, SyncServer } from '../../src/index.ts';
import type { SyncStore } from '../../src/store.ts';

/** The shop of the fixtures, see protocol/v1/README.md. */

export interface ShopSession extends Session {
  isManager: boolean;
  isRevoked: boolean;
}

export interface Change {
  do: 'put' | 'remove' | 'restart' | 'forget' | 'revoke';
  shop?: string;
  user?: string;
  record?: { collection: string; id: string; value?: JsonObject };
}

type Sale = { id: string; product: string; count: number };

function text(value: unknown): string {
  if (typeof value !== 'string' || value === '') throw new TypeError('Not a text.');
  return value;
}

export class Shop<Db> {
  readonly store: SyncStore<Db>;
  readonly options: Partial<SyncServerOptions<ShopSession, Db>>;
  readonly revoked = new Set<string>();
  readonly errors: unknown[] = [];
  sync: SyncServer<ShopSession, Db>;

  constructor(store: SyncStore<Db>, options: Partial<SyncServerOptions<ShopSession, Db>> = {}) {
    this.store = store;
    this.options = options;
    this.sync = this.#start();
  }

  #start(): SyncServer<ShopSession, Db> {
    const users: Record<string, [shop: string, isManager: boolean]> = {
      anna: ['1', true],
      ben: ['1', false],
      carl: ['2', true],
    };
    const sell: Operation<ShopSession, Db, Sale> = {
      parse(input) {
        const count = input.count;
        if (!Number.isInteger(count) || (count as number) < 1) throw new TypeError('Not a count.');
        return { id: text(input.id), product: text(input.product), count: count as number };
      },
      mayRun: (session) => !session.isRevoked,
      async run(sale, write) {
        const product = await write.get('products', sale.product);
        if (!product) return write.refuse('no_product');
        const stock = (product.stock as number) - sale.count;
        if (stock < 0) write.refuse('sold_out');
        write.put('products', sale.product, { ...product, stock });
        write.put('sales', sale.id, sale);
      },
    };
    const pay: Operation<ShopSession, Db, { amount: unknown }> = {
      parse: ({ amount }) => ({ amount }),
      mayRun: (session) => !session.isRevoked,
      run: ({ amount }, write) => {
        if (amount === 0) write.refuse('no_money');
      },
    };
    return new SyncServer<ShopSession, Db>({
      store: this.store,
      authenticate: (request) => {
        const name = request.headers.get('authorization')?.replace('Bearer ', '') ?? '';
        const user = Object.hasOwn(users, name) ? users[name] : undefined;
        if (!user) return null;
        const [shop, isManager] = user;
        return {
          partition: shop,
          principal: name,
          access: isManager ? 'manager' : 'seller',
          isManager,
          isRevoked: this.revoked.has(name),
        };
      },
      feeds: {
        shop: {
          collections: ['products', 'sales'],
          mayRead: (session) => !session.isRevoked,
          view({ collection, value }, session) {
            if (session.isManager || collection !== 'products') return value;
            const { cost: _, ...rest } = value;
            return rest;
          },
        },
      },
      operations: {
        sell,
        pay,
        'products.edit': recordEdits<ShopSession, Db>({
          collection: 'products',
          fields: ['name', 'price', 'stock', 'cost'],
          mayEdit: (session) => session.isManager && !session.isRevoked,
          assignId: (id) => (id.startsWith('new-') ? randomUUID() : id),
        }),
        break: {
          parse: (input) => input,
          run() {
            throw new Error('Nobody expected this.');
          },
        },
      },
      hintInterval: 10,
      onError: (error) => this.errors.push(error),
      ...this.options,
    });
  }

  /** Does what a fixture says happens on the server. */
  async do(change: Change): Promise<void> {
    const edit = (work: (changes: Changes<Db>) => void) =>
      this.sync.change(change.shop ?? '1', work);
    switch (change.do) {
      case 'put': {
        const { collection, id, value } = change.record!;
        return edit((changes) => changes.put(collection, id, value!));
      }
      case 'remove': {
        const { collection, id } = change.record!;
        return edit((changes) => changes.remove(collection, id));
      }
      case 'restart':
        await this.sync.close();
        this.sync = this.#start();
        return;
      case 'forget':
        return this.store.prune({ changes: new Date(Date.now() + 60_000), receipts: new Date(0) });
      case 'revoke':
        this.revoked.add(change.user!);
    }
  }
}
