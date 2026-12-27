/** A JSON object, as `JSON.parse` returns it. */
export type JsonObject = { [name: string]: unknown };

/** The user that a request belongs to, and the data they work with. */
export interface Session {
  /**
   * Whose data this is, for example a shop. Sessions with the same partition
   * share their records. Take it from the credentials, never from a parameter.
   */
  partition: string;

  /** The user. Writes are recognized for each user separately. */
  principal: string;

  /**
   * Changes when this user may see other records or fields than before, for
   * example the name of their role. Their devices then read everything again.
   */
  access?: string;
}

/** A record as the server has it. */
export interface StoredRecord {
  collection: string;
  id: string;
  /** Rises by one with each change. */
  revision: number;
  /** `null` if the record was removed. */
  value: JsonObject | null;
}

/** Reads and changes records in one transaction. */
export interface Changes<Db> {
  /**
   * What the store uses for the transaction, such as a PostgreSQL client. Use it
   * to change your own tables together with the records. Never commit or roll
   * back with it.
   */
  readonly db: Db;

  /** Returns a record with the changes made so far, or `null`. */
  get(collection: string, id: string): Promise<JsonObject | null>;

  /** Adds or replaces a record. */
  put(collection: string, id: string, value: JsonObject): void;

  /** Removes a record, if it is there. */
  remove(collection: string, id: string): void;
}

/** A write from a device while it is applied. */
export interface Write<S extends Session, Db> extends Changes<Db> {
  /** Who sent it. */
  readonly session: S;

  /** The ID that the device gave it. */
  readonly id: string;

  /**
   * Refuses the whole write, and undoes what it did. The device shows `code`, a
   * fixed word such as `sold_out`, never text about a person.
   */
  refuse(code: string): never;

  /**
   * Refuses the write if the device did not say which version of the record it
   * knew. If it did, the version was compared before.
   */
  requireBase(collection: string, id: string): void;

  /** Tells the device that its new record `id` is now called `assigned`. */
  assignId(collection: string, id: string, assigned: string): void;
}

/** What a device can ask the server to do. */
export interface Operation<S extends Session, Db, I = JsonObject> {
  /** The versions of the input that {@link parse} can read. The default is 1. */
  versions?: readonly number[];

  /**
   * Checks the input and returns it in the form that {@link run} needs. If it
   * throws, the write is refused with `invalid_input`.
   */
  parse(input: JsonObject, version: number): I;

  /** Whether this user may do this. Without it, every session may. */
  mayRun?(session: S, input: I): boolean | Promise<boolean>;

  /**
   * Applies the operation. If it throws, nothing of the write is kept and the
   * device tries again later. It can run again, so send emails and the like only
   * after the change is saved.
   */
  run(input: I, write: Write<S, Db>): void | Promise<void>;
}

/** An ordered list of changes that devices follow. */
export interface Feed<S extends Session> {
  /** What it contains. A collection belongs to one feed. */
  collections: readonly string[];

  /** Whether this user may read it. Without it, every session may. */
  mayRead?(session: S): boolean;

  /**
   * Returns what this user sees of a record, or `null` to hide it. It must
   * depend only on its arguments. If the answer changes for another reason, such
   * as a new role, change {@link Session.access} too.
   *
   * Devices learn that a hidden record exists and was changed, but not more. Use
   * another partition if that is too much.
   */
  view?(record: StoredRecord & { value: JsonObject }, session: S): JsonObject | null;
}

/** The final result of a write. */
export interface Receipt {
  status: 'applied' | 'rejected' | 'conflict';
  code?: string;
  records?: StoredRecord[];
  ids?: { collection: string; id: string; assigned: string }[];
}

/** Thrown to refuse a write. */
export class Refusal extends Error {
  readonly code: string;

  constructor(code: string) {
    super(`The write was refused: ${code}`);
    this.name = 'Refusal';
    this.code = /^[a-z][a-z0-9_]{0,63}$/.test(code) ? code : 'rejected';
  }
}
