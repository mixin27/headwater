import { isObject, isRecordId } from './json.ts';
import type { StoreWriter } from './store.ts';
import type { Changes, JsonObject, Session, StoredRecord, Write } from './types.ts';
import { Refusal } from './types.ts';

export type Base = { collection: string; id: string; revision: number | null };

const keyOf = (collection: string, id: string) => JSON.stringify([collection, id]);

/** Collects changes, so that a record that changes twice gets one new revision. */
export class ChangeSet<Db> implements Changes<Db> {
  readonly db: Db;
  readonly #store: StoreWriter<Db>;
  readonly #collections: ReadonlySet<string>;
  readonly #changes = new Map<
    string,
    { collection: string; id: string; value: JsonObject | null }
  >();

  constructor(store: StoreWriter<Db>, collections: ReadonlySet<string>) {
    this.db = store.db;
    this.#store = store;
    this.#collections = collections;
  }

  async get(collection: string, id: string): Promise<JsonObject | null> {
    this.#check(collection, id);
    const change = this.#changes.get(keyOf(collection, id));
    const value = change ? change.value : (await this.#store.record(collection, id))?.value;
    return value ? structuredClone(value) : null;
  }

  put(collection: string, id: string, value: JsonObject): void {
    this.#check(collection, id);
    if (!isObject(value)) throw new TypeError('A record must be a JSON object.');
    // The value as a device will read it, and safe from later changes.
    this.#set(collection, id, JSON.parse(JSON.stringify(value)) as JsonObject);
  }

  remove(collection: string, id: string): void {
    this.#check(collection, id);
    this.#set(collection, id, null);
  }

  async save(source: { principal: string; write: string } | null): Promise<StoredRecord[]> {
    const changes = [];
    for (const change of this.#changes.values()) {
      if (change.value === null) {
        const record = await this.#store.record(change.collection, change.id);
        if (!record?.value) continue;
      }
      changes.push(change);
    }
    return changes.length > 0 ? this.#store.save(changes, source) : [];
  }

  #set(collection: string, id: string, value: JsonObject | null): void {
    this.#changes.set(keyOf(collection, id), { collection, id, value });
  }

  #check(collection: string, id: string): void {
    if (!this.#collections.has(collection)) {
      throw new TypeError(`No feed has the collection "${collection}".`);
    }
    if (!isRecordId(id)) throw new TypeError('The ID of a record is not valid.');
  }
}

export class DeviceWrite<S extends Session, Db> extends ChangeSet<Db> implements Write<S, Db> {
  readonly session: S;
  readonly id: string;
  readonly ids: { collection: string; id: string; assigned: string }[] = [];
  readonly #bases: ReadonlySet<string>;

  constructor(
    store: StoreWriter<Db>,
    collections: ReadonlySet<string>,
    session: S,
    id: string,
    bases: readonly Base[],
  ) {
    super(store, collections);
    this.session = session;
    this.id = id;
    this.#bases = new Set(bases.map((base) => keyOf(base.collection, base.id)));
  }

  refuse(code: string): never {
    throw new Refusal(code);
  }

  requireBase(collection: string, id: string): void {
    if (!this.#bases.has(keyOf(collection, id))) this.refuse('invalid_write');
  }

  assignId(collection: string, id: string, assigned: string): void {
    if (!isRecordId(assigned)) throw new TypeError('The assigned ID is not valid.');
    this.ids.push({ collection, id, assigned });
  }
}
