import type { JsonObject, Receipt, StoredRecord } from './types.ts';

/** Where a partition is in its list of changes. */
export interface PartitionState {
  /** Identifies the numbering. Cursors of another one are not valid. */
  epoch: string;
  /** The number of the last change. */
  position: number;
  /** Changes up to this one are no longer listed. */
  oldest: number;
}

/** Records that changed, and up to where. */
export interface ChangePage {
  records: (StoredRecord & { writes: string[] })[];
  position: number;
  hasMore: boolean;
}

/** Reads one partition as it is at one moment. */
export interface StoreReader {
  state(): Promise<PartitionState>;

  /** Existing records after `after`, in the order of collection and ID. */
  existing(
    collections: readonly string[],
    after: readonly [collection: string, id: string] | null,
    limit: number,
  ): Promise<StoredRecord[]>;

  /**
   * The current state of the records that changed after `position`. It never
   * divides a write, so it can return more than `limit`.
   *
   * `writes` are all writes of `principal` to the record after `position`, also
   * those that are beyond this page, because the data already has them.
   */
  changes(
    collections: readonly string[],
    position: number,
    limit: number,
    principal: string,
  ): Promise<ChangePage>;
}

/** Changes one partition. Nobody else can change it meanwhile. */
export interface StoreWriter<Db> {
  readonly db: Db;
  receipt(principal: string, id: string): Promise<{ digest: string; receipt: Receipt } | null>;
  saveReceipt(principal: string, id: string, digest: string, receipt: Receipt): Promise<void>;
  record(collection: string, id: string): Promise<StoredRecord | null>;

  /** Runs `work`. If it throws, what it did to the database is undone. */
  attempt<T>(work: () => Promise<T>): Promise<T>;

  /** Saves changes as one entry of the list, and returns the new records. */
  save(
    changes: { collection: string; id: string; value: JsonObject | null }[],
    source: { principal: string; write: string } | null,
  ): Promise<StoredRecord[]>;
}

/** Saves records, changes and receipts. */
export interface SyncStore<Db> {
  read<T>(partition: string, work: (reader: StoreReader) => Promise<T>): Promise<T>;

  /**
   * Runs `work` in a transaction. Changes of one partition must become visible
   * in the order of their positions. If it is not known whether the transaction
   * was saved, it throws an {@link UnknownOutcome}.
   */
  write<T>(partition: string, work: (writer: StoreWriter<Db>) => Promise<T>): Promise<T>;

  /**
   * Calls `onChange` after changes by any server that uses the same database.
   * `null` means that anything may have changed. Returns a function that stops.
   */
  listen(
    onChange: (partition: string | null, collections: string[] | null) => void,
  ): Promise<() => Promise<void>>;

  /** Drops old changes, removed records and receipts. */
  prune(before: { changes: Date; receipts: Date }): Promise<void>;

  /**
   * Makes all devices read everything again, and raises all revisions so that
   * nobody keeps data from the time after the backup.
   */
  resetAfterRestore(): Promise<void>;
}

/** It is not known whether a transaction was saved. */
export class UnknownOutcome extends Error {
  constructor(cause: unknown) {
    super('It is not known whether the transaction was saved.', { cause });
    this.name = 'UnknownOutcome';
  }
}

/** How far {@link SyncStore.resetAfterRestore} raises revisions. */
export const revisionStep = 1_000_000;
