import { digestOf, isName, isObject, isRecordId } from './json.ts';
import { ChangeStreams } from './streams.ts';
import type { PartitionState, SyncStore } from './store.ts';
import { UnknownOutcome } from './store.ts';
import type {
  Changes,
  Feed,
  JsonObject,
  Operation,
  Receipt,
  Session,
  StoredRecord,
} from './types.ts';
import { Refusal } from './types.ts';
import type { Base } from './write.ts';
import { ChangeSet, DeviceWrite } from './write.ts';

const day = 24 * 60 * 60 * 1000;

/** What a server does. See {@link SyncServer}. */
export interface SyncServerOptions<S extends Session, Db> {
  /** Where records, changes and receipts are saved. */
  store: SyncStore<Db>;

  /**
   * Finds out who sent a request, from its headers. Returns `null` if nobody is
   * signed in. It is called for every request, and again while a stream is open.
   */
  authenticate(request: Request): S | null | Promise<S | null>;

  /** What devices can read, by name. */
  feeds: Readonly<Record<string, Feed<S>>>;

  /** What devices can do, by name. Nothing else can be changed. */
  // The inputs differ, and only the operation itself uses its own.
  operations: Readonly<Record<string, Operation<S, Db, any>>>;

  /** Where the endpoints are. The default is `/sync`, for `/sync/v1/pull`. */
  path?: string;

  /** The largest body of a request, at least the default of 1 MiB. */
  maxBytes?: number;

  /** The most records in a page. The default is 500. */
  maxPageSize?: number;

  /** How long {@link SyncServer.prune} keeps receipts, at least 30 days. */
  receiptDays?: number;

  /**
   * How long {@link SyncServer.prune} keeps changes. A device that was away for
   * longer reads everything again. The default is 30 days.
   */
  changeDays?: number;

  /**
   * The shortest time between two hints on one stream, in milliseconds. The
   * default is 1,000.
   */
  hintInterval?: number;

  /**
   * Hears of unexpected errors, for your log. They can hold private data. The
   * default writes them to `console.error`.
   */
  onError?(error: unknown, where: string): void;
}

/** An answer that is not a result. */
class HttpProblem extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

/** The device based its write on an older state. */
class Outdated extends Error {
  readonly records: StoredRecord[];

  constructor(records: StoredRecord[]) {
    super('Records changed.');
    this.records = records;
  }
}

type Cursor =
  | { kind: 'start'; position: number; after: [string, string] }
  | { kind: 'changes'; position: number };

type Definition<S extends Session, Db> = Operation<S, Db, unknown> & { versions: readonly number[] };

type Call<S extends Session, Db> = {
  definition: Definition<S, Db>;
  input: unknown;
};

const maxWrites = 50;
const maxOperations = 100;

/** How long a request with writes may go on before the rest has to come again. */
const pushTime = 20_000;

/** How long a device waits after an unexpected error. */
const retryAfter = 5000;

/**
 * Answers devices that use version 1 of the headwater sync protocol.
 *
 * ```ts
 * const sync = new SyncServer({
 *   store: new PostgresStore(pool),
 *   authenticate: (request) => sessionOf(request.headers.get('authorization')),
 *   feeds: { shop: { collections: ['products', 'sales'] } },
 *   operations: { sell },
 * });
 *
 * http.createServer(nodeHandler(sync)).listen(8080);
 * ```
 */
export class SyncServer<S extends Session, Db> {
  readonly #options: SyncServerOptions<S, Db>;
  readonly #store: SyncStore<Db>;
  readonly #path: string;
  readonly #feeds: ReadonlyMap<string, Feed<S>>;
  readonly #feedOf = new Map<string, Feed<S>>();
  readonly #collections: ReadonlySet<string>;
  readonly #operations: ReadonlyMap<string, Definition<S, Db>>;
  readonly #maxBytes: number;
  readonly #maxPageSize: number;
  readonly #receiptDays: number;
  readonly #changeDays: number;
  readonly #streams: ChangeStreams<S>;

  constructor(options: SyncServerOptions<S, Db>) {
    this.#options = options;
    this.#store = options.store;
    this.#path = `/${options.path ?? 'sync'}`.replace(/\/+/g, '/').replace(/\/$/, '');
    this.#maxBytes = options.maxBytes ?? 1024 * 1024;
    this.#maxPageSize = options.maxPageSize ?? 500;
    this.#receiptDays = options.receiptDays ?? 30;
    this.#changeDays = options.changeDays ?? 30;
    // Devices rely on these without asking.
    if (!(this.#maxBytes >= 1024 * 1024)) throw new RangeError('maxBytes must be at least 1 MiB.');
    if (!(this.#receiptDays >= 30)) throw new RangeError('receiptDays must be at least 30.');
    if (!(this.#changeDays >= 0)) throw new RangeError('changeDays must not be negative.');
    if (!(this.#maxPageSize >= 1)) throw new RangeError('maxPageSize must be at least 1.');

    this.#feeds = new Map(Object.entries(options.feeds));
    for (const [name, feed] of this.#feeds) {
      for (const each of [name, ...feed.collections]) {
        if (!isName(each)) throw new TypeError('The name of a feed or collection is not valid.');
      }
      for (const collection of feed.collections) {
        if (this.#feedOf.has(collection)) {
          throw new TypeError(`The collection "${collection}" is in two feeds.`);
        }
        this.#feedOf.set(collection, feed);
      }
    }
    this.#collections = new Set(this.#feedOf.keys());
    this.#operations = new Map(
      Object.entries(options.operations).map(([name, operation]) => {
        if (!isName(name)) throw new TypeError('The name of an operation is not valid.');
        // Methods of the operation keep their `this`.
        const definition: Definition<S, Db> = Object.create(operation, {
          versions: { value: operation.versions ?? [1] },
        });
        return [name, definition];
      }),
    );
    this.#streams = new ChangeStreams({
      store: this.#store,
      interval: options.hintInterval ?? 1000,
      isCurrent: async (request, session, feeds) => {
        const now = await this.#authenticate(request);
        return (
          now.partition === session.partition &&
          now.principal === session.principal &&
          now.access === session.access &&
          feeds.every((name) => this.#mayRead(this.#feeds.get(name)!, now))
        );
      },
      collectionsOf: (feed) => this.#feeds.get(feed)!.collections,
      onError: (error) => this.#report(error, 'subscribe'),
    });
  }

  /**
   * Answers a request, or returns `null` if its path belongs to something else.
   *
   * This takes and returns the standard `Request` and `Response`, as many
   * frameworks do. Use {@link nodeHandler} for `node:http` and Express.
   */
  async handle(request: Request): Promise<Response | null> {
    const url = new URL(request.url);
    const prefix = `${this.#path}/v1/`;
    if (!url.pathname.startsWith(prefix)) return null;
    const endpoint = url.pathname.slice(prefix.length);
    try {
      const methods: Record<string, string> = {
        capabilities: 'GET',
        pull: 'GET',
        push: 'POST',
        subscribe: 'GET',
      };
      const method = Object.hasOwn(methods, endpoint) ? methods[endpoint] : undefined;
      if (!method) throw new HttpProblem(404, 'not_found');
      if (request.method !== method) throw new HttpProblem(405, 'method_not_allowed');
      const session = await this.#authenticate(request);
      switch (endpoint) {
        case 'capabilities':
          return answer(200, this.#capabilities());
        case 'pull':
          return answer(200, await this.#pull(session, url.searchParams));
        case 'push':
          return answer(200, await this.#push(session, request));
        default: {
          const feeds = [...new Set(url.searchParams.getAll('feed'))];
          if (feeds.length === 0) throw new HttpProblem(400, 'invalid_request');
          for (const name of feeds) this.#feed(name, session);
          return await this.#streams.open(request, session, feeds);
        }
      }
    } catch (error) {
      if (error instanceof HttpProblem) {
        return answer(error.status, { error: { code: error.code } });
      }
      this.#report(error, endpoint);
      return answer(503, { error: { code: 'unavailable' } }, { 'retry-after': '5' });
    }
  }

  /**
   * Changes records from the server, for example after an edit in the back
   * office. Devices then learn about it. It either happens completely or, if
   * `work` throws, not at all.
   *
   * To change your own tables in the same transaction, use `changes.db`.
   */
  change<T>(partition: string, work: (changes: Changes<Db>) => Promise<T> | T): Promise<T> {
    checkScope(partition);
    return this.#store.write(partition, async (writer) => {
      const changes = new ChangeSet(writer, this.#collections);
      const result = await work(changes);
      await changes.save(null);
      return result;
    });
  }

  /** Drops what is older than the configured days. Call it once a day. */
  prune(): Promise<void> {
    const before = (days: number) => new Date(Date.now() - days * day);
    return this.#store.prune({
      changes: before(this.#changeDays),
      receipts: before(this.#receiptDays),
    });
  }

  /** Ends all open streams. Devices connect again to another server. */
  close(): Promise<void> {
    return this.#streams.close();
  }

  #report(error: unknown, where: string): void {
    const { onError } = this.#options;
    try {
      onError ? onError(error, where) : console.error(`headwater: ${where}`, error);
    } catch {
      // A broken log must not change what a device is told.
    }
  }

  async #authenticate(request: Request): Promise<S> {
    const session = await this.#options.authenticate(request);
    if (!session) throw new HttpProblem(401, 'unauthenticated');
    checkScope(session.partition);
    checkScope(session.principal);
    return session;
  }

  #mayRead(feed: Feed<S>, session: S): boolean {
    return feed.mayRead?.(session) ?? true;
  }

  #feed(name: string | null, session: S): Feed<S> {
    if (!name) throw new HttpProblem(400, 'invalid_request');
    const feed = this.#feeds.get(name);
    if (!feed) throw new HttpProblem(404, 'unknown_feed');
    if (!this.#mayRead(feed, session)) throw new HttpProblem(403, 'forbidden');
    return feed;
  }

  #capabilities(): JsonObject {
    return {
      protocol: 1,
      receiptDays: this.#receiptDays,
      maxWrites,
      maxOperations,
      maxBytes: this.#maxBytes,
      maxPageSize: this.#maxPageSize,
      subscribe: true,
      feeds: [...this.#feeds.keys()],
      operations: [...this.#operations].map(([name, { versions }]) => ({ name, versions })),
    };
  }

  // Reading.

  async #pull(session: S, query: URLSearchParams): Promise<JsonObject> {
    const name = query.get('feed');
    const feed = this.#feed(name, session);
    const asked = query.get('limit') ?? `${this.#maxPageSize}`;
    if (!/^[1-9][0-9]{0,8}$/.test(asked)) throw new HttpProblem(400, 'invalid_request');
    const limit = Math.min(Number(asked), this.#maxPageSize);
    const text = query.get('cursor');
    return this.#store.read(session.partition, async (reader) => {
      const state = await reader.state();
      const owner = [name!, state.epoch, session.principal, session.access ?? null];
      const cursor = text === null ? null : readCursor(text, owner, state);
      if (cursor?.kind === 'changes') {
        const page = await reader.changes(
          feed.collections,
          cursor.position,
          limit,
          session.principal,
        );
        return {
          records: page.records.map((record) => ({
            ...toWire(record, feed, session),
            ...(record.writes.length > 0 && { writes: record.writes }),
          })),
          cursor: writeCursor({ kind: 'changes', position: page.position }, owner),
          hasMore: page.hasMore,
        };
      }
      // What changes from now on follows after the last page.
      const position = cursor?.position ?? state.position;
      const found = await reader.existing(feed.collections, cursor?.after ?? null, limit + 1);
      const records = found.slice(0, limit);
      const last = records.at(-1);
      const isOver = found.length <= limit;
      return {
        records: records
          .map((record) => toWire(record, feed, session))
          .filter((record) => !record.removed),
        cursor: writeCursor(
          isOver
            ? { kind: 'changes', position }
            : { kind: 'start', position, after: [last!.collection, last!.id] },
          owner,
        ),
        hasMore: !isOver || state.position > position,
      };
    });
  }

  // Writing.

  async #push(session: S, request: Request): Promise<JsonObject> {
    const type = request.headers.get('content-type')?.split(';')[0]?.trim().toLowerCase();
    if (type !== 'application/json') throw new HttpProblem(415, 'unsupported_media_type');
    let body: unknown;
    try {
      body = JSON.parse(await readText(request, this.#maxBytes));
    } catch (error) {
      if (error instanceof HttpProblem) throw error;
      throw new HttpProblem(400, 'invalid_request');
    }
    const writes = isObject(body) ? body.writes : null;
    if (
      !Array.isArray(writes) ||
      writes.length === 0 ||
      !writes.every((write) => isObject(write) && isName(write.id))
    ) {
      throw new HttpProblem(400, 'invalid_request');
    }
    if (writes.length > maxWrites) throw new HttpProblem(413, 'too_large');

    const start = performance.now();
    const results: JsonObject[] = [];
    let isDown = false;
    for (const write of writes as (JsonObject & { id: string })[]) {
      const { id } = write;
      if (isDown || performance.now() - start > pushTime) {
        results.push({ id, status: 'retry', afterMs: isDown ? retryAfter : 0 });
        continue;
      }
      let digest: string;
      try {
        digest = digestOf(write.operations);
      } catch {
        results.push({ id, status: 'rejected', code: 'invalid_write' });
        continue;
      }
      let isOwnError = false;
      try {
        const receipt = await this.#apply(session, write, digest, () => (isOwnError = true));
        results.push({ id, ...this.#show(receipt, session) });
      } catch (error) {
        this.#report(error, 'push');
        if (error instanceof UnknownOutcome) {
          results.push({ id, status: 'unknown' });
        } else {
          results.push({ id, status: 'retry', afterMs: retryAfter });
        }
        // If the store has a problem, the other writes would only wait for it.
        isDown = !isOwnError;
      }
    }
    return { results };
  }

  /**
   * Applies a write, or returns what became of it before. Calls `onOwnError` if
   * an operation of the app failed.
   */
  #apply(
    session: S,
    write: JsonObject & { id: string },
    digest: string,
    onOwnError: () => void,
  ): Promise<Receipt> {
    return this.#store.write(session.partition, async (writer) => {
      const known = await writer.receipt(session.principal, write.id);
      if (known) {
        return known.digest === digest
          ? known.receipt
          : { status: 'rejected', code: 'id_reused' };
      }
      let receipt: Receipt;
      try {
        receipt = await writer.attempt(async (): Promise<Receipt> => {
          const bases = readBases(write.bases);
          let changes: DeviceWrite<S, Db>;
          try {
            const calls = await this.#readCalls(session, write.operations);
            const outdated = await this.#outdated(bases, (collection, id) =>
              writer.record(collection, id),
            );
            if (outdated.length > 0) throw new Outdated(outdated);
            changes = new DeviceWrite(writer, this.#collections, session, write.id, bases);
            for (const { definition, input } of calls) await definition.run(input, changes);
          } catch (error) {
            onOwnError();
            throw error;
          }
          const records = await changes.save({ principal: session.principal, write: write.id });
          return {
            status: 'applied',
            records,
            ...(changes.ids.length > 0 && { ids: changes.ids }),
          };
        });
      } catch (error) {
        if (error instanceof Refusal) receipt = { status: 'rejected', code: error.code };
        else if (error instanceof Outdated) receipt = { status: 'conflict', records: error.records };
        else throw error;
      }
      await writer.saveReceipt(session.principal, write.id, digest, receipt);
      return receipt;
    });
  }

  async #readCalls(session: S, operations: unknown): Promise<Call<S, Db>[]> {
    if (
      !Array.isArray(operations) ||
      operations.length === 0 ||
      operations.length > maxOperations ||
      !operations.every(
        (each) => isObject(each) && isName(each.name) && isObject(each.input),
      )
    ) {
      throw new Refusal('invalid_write');
    }
    const calls: Call<S, Db>[] = [];
    for (const { name, version, input } of operations) {
      const definition = this.#operations.get(name);
      if (!definition?.versions.includes(version)) throw new Refusal('unsupported_operation');
      let parsed: unknown;
      try {
        parsed = definition.parse(input, version);
      } catch (error) {
        throw error instanceof Refusal ? error : new Refusal('invalid_input');
      }
      if (definition.mayRun && !(await definition.mayRun(session, parsed))) {
        throw new Refusal('forbidden');
      }
      calls.push({ definition, input: parsed });
    }
    return calls;
  }

  /** Returns the records that are not as the device knew them. */
  async #outdated(
    bases: readonly Base[],
    find: (collection: string, id: string) => Promise<StoredRecord | null>,
  ): Promise<StoredRecord[]> {
    const outdated: StoredRecord[] = [];
    for (const { collection, id, revision } of bases) {
      const record = await find(collection, id);
      const isSame = revision === null ? !record?.value : record?.revision === revision;
      // A revision of 0 is left out of the answer, see `toWire`.
      if (!isSame) outdated.push(record ?? { collection, id, revision: 0, value: null });
    }
    return outdated;
  }

  /** What this user may know of a result now. */
  #show({ status, code, records, ids }: Receipt, session: S): JsonObject {
    if (status === 'rejected') return { status, code };
    const visible = (records ?? []).flatMap((record) => {
      const feed = this.#feedOf.get(record.collection);
      return feed && this.#mayRead(feed, session) ? [toWire(record, feed, session)] : [];
    });
    return { status, records: visible, ...(ids && { ids }) };
  }
}

function toWire<S extends Session>(record: StoredRecord, feed: Feed<S>, session: S): JsonObject {
  const { collection, id, revision, value } = record;
  const shown =
    value && feed.view ? feed.view({ collection, id, revision, value }, session) : value;
  return {
    collection,
    id,
    ...(revision > 0 && { revision: `${revision}` }),
    ...(shown ? { value: shown } : { removed: true }),
  };
}

function readBases(json: unknown): Base[] {
  if (json === undefined) return [];
  if (!Array.isArray(json)) throw new Refusal('invalid_write');
  return json.map((base) => {
    if (
      !isObject(base) ||
      !isName(base.collection) ||
      !isRecordId(base.id) ||
      (base.revision !== null &&
        (typeof base.revision !== 'string' || !/^[1-9][0-9]{0,15}$/.test(base.revision)))
    ) {
      throw new Refusal('invalid_write');
    }
    return {
      collection: base.collection,
      id: base.id,
      revision: base.revision === null ? null : Number(base.revision),
    };
  });
}

/**
 * A cursor says where to go on, and to whom it belongs. It gives no access: every
 * request is checked by itself.
 */
function writeCursor(cursor: Cursor, owner: unknown[]): string {
  const after = cursor.kind === 'start' ? cursor.after : [];
  const json = JSON.stringify([digestOf(owner).slice(0, 16), cursor.position, ...after]);
  return Buffer.from(json).toString('base64url');
}

function readCursor(text: string, owner: unknown[], state: PartitionState): Cursor {
  let json: unknown;
  try {
    json = JSON.parse(Buffer.from(text, 'base64url').toString());
  } catch {
    json = null;
  }
  if (Array.isArray(json)) {
    const [of, position, collection, id] = json;
    if (
      of === digestOf(owner).slice(0, 16) &&
      Number.isSafeInteger(position) &&
      position >= state.oldest &&
      position <= state.position
    ) {
      if (json.length === 2) return { kind: 'changes', position };
      if (json.length === 4 && typeof collection === 'string' && isRecordId(id)) {
        return { kind: 'start', position, after: [collection, id] };
      }
    }
  }
  throw new HttpProblem(410, 'cursor_expired');
}

function checkScope(name: string): void {
  if (typeof name !== 'string' || !/^[^\u0000]{1,200}$/.test(name)) {
    throw new TypeError('A partition or principal must have 1 to 200 characters.');
  }
}

async function readText(request: Request, maxBytes: number): Promise<string> {
  if (Number(request.headers.get('content-length')) > maxBytes) {
    throw new HttpProblem(413, 'too_large');
  }
  const parts: Uint8Array[] = [];
  let size = 0;
  for await (const part of request.body ?? []) {
    size += part.length;
    if (size > maxBytes) throw new HttpProblem(413, 'too_large');
    parts.push(part);
  }
  return new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(parts));
}

function answer(status: number, body: JsonObject, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers },
  });
}
