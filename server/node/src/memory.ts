import { randomUUID } from 'node:crypto';
import type { ChangePage, StoreReader, StoreWriter, SyncStore } from './store.ts';
import { revisionStep } from './store.ts';
import type { Receipt, StoredRecord } from './types.ts';

type Entry = {
  position: number;
  collection: string;
  id: string;
  principal: string | null;
  write: string | null;
  at: number;
};

class Partition {
  epoch: string = randomUUID();
  position = 0;
  oldest = 0;
  floor = 0;
  records = new Map<string, StoredRecord & { position: number }>();
  log: Entry[] = [];
  receipts = new Map<string, { digest: string; receipt: Receipt; at: number }>();
  /** Runs one transaction after the other. */
  queue: Promise<unknown> = Promise.resolve();
}

const keyOf = (...parts: string[]) => JSON.stringify(parts);
const compare = (a: string, b: string) => Buffer.compare(Buffer.from(a), Buffer.from(b));

/**
 * Keeps everything in memory, for tests. All data is lost when the process ends,
 * so never use it for real writes.
 */
export class MemoryStore implements SyncStore<undefined> {
  readonly #partitions = new Map<string, Partition>();
  readonly #listeners = new Set<(partition: string | null, collections: string[] | null) => void>();

  #partition(name: string): Partition {
    let partition = this.#partitions.get(name);
    if (!partition) this.#partitions.set(name, (partition = new Partition()));
    return partition;
  }

  #run<T>(partition: Partition, work: () => Promise<T>): Promise<T> {
    const result = partition.queue.then(work);
    partition.queue = result.catch(() => {});
    return result;
  }

  read<T>(name: string, work: (reader: StoreReader) => Promise<T>): Promise<T> {
    const partition = this.#partition(name);
    return this.#run(partition, () =>
      work({
        async state() {
          const { epoch, position, oldest } = partition;
          return { epoch, position, oldest };
        },
        async existing(collections, after, limit) {
          return [...partition.records.values()]
            .filter((record) => record.value && collections.includes(record.collection))
            .sort((a, b) => compare(a.collection, b.collection) || compare(a.id, b.id))
            .filter(
              ({ collection, id }) =>
                !after || (compare(collection, after[0]) || compare(id, after[1])) > 0,
            )
            .slice(0, limit)
            .map((record) => structuredClone(record));
        },
        async changes(collections, position, limit, principal): Promise<ChangePage> {
          const log = partition.log.filter(
            (entry) => entry.position > position && collections.includes(entry.collection),
          );
          let end = partition.position;
          const next = log[limit];
          if (next) {
            const whole = log.filter((entry) => entry.position < next.position);
            end = whole.at(-1)?.position ?? next.position;
          }
          const keys = new Set(
            log
              .filter((entry) => entry.position <= end)
              .map((entry) => keyOf(entry.collection, entry.id)),
          );
          return {
            records: [...keys].map((key) => ({
              ...structuredClone(partition.records.get(key)!),
              writes: [
                ...new Set(
                  log
                    .filter(
                      (entry) =>
                        keyOf(entry.collection, entry.id) === key && entry.principal === principal,
                    )
                    .map((entry) => entry.write!),
                ),
              ],
            })),
            position: end,
            hasMore: log.some((entry) => entry.position > end),
          };
        },
      }),
    );
  }

  write<T>(name: string, work: (writer: StoreWriter<undefined>) => Promise<T>): Promise<T> {
    const partition = this.#partition(name);
    return this.#run(partition, async () => {
      // Nothing changes before the end, so there is nothing to undo.
      const commits: (() => void)[] = [];
      const writer: StoreWriter<undefined> = {
        db: undefined,
        async receipt(principal, id) {
          return structuredClone(partition.receipts.get(keyOf(principal, id)) ?? null);
        },
        async saveReceipt(principal, id, digest, receipt) {
          const saved = structuredClone({ digest, receipt, at: Date.now() });
          commits.push(() => partition.receipts.set(keyOf(principal, id), saved));
        },
        async record(collection, id) {
          return structuredClone(partition.records.get(keyOf(collection, id)) ?? null);
        },
        attempt: (work) => work(),
        save: async (changes, source) => {
          const position = partition.position + 1;
          const records = changes.map(({ collection, id, value }) => ({
            collection,
            id,
            revision:
              (partition.records.get(keyOf(collection, id))?.revision ?? partition.floor) + 1,
            value: structuredClone(value),
          }));
          commits.push(() => {
            partition.position = position;
            for (const record of records) {
              const { collection, id } = record;
              partition.records.set(keyOf(collection, id), { ...structuredClone(record), position });
              partition.log.push({
                position,
                collection,
                id,
                principal: source?.principal ?? null,
                write: source?.write ?? null,
                at: Date.now(),
              });
            }
            const collections = [...new Set(records.map((record) => record.collection))];
            for (const listener of this.#listeners) listener(name, collections);
          });
          return records;
        },
      };
      const result = await work(writer);
      for (const commit of commits) commit();
      return result;
    });
  }

  async listen(
    onChange: (partition: string | null, collections: string[] | null) => void,
  ): Promise<() => Promise<void>> {
    this.#listeners.add(onChange);
    return async () => void this.#listeners.delete(onChange);
  }

  async prune(before: { changes: Date; receipts: Date }): Promise<void> {
    for (const partition of this.#partitions.values()) {
      await this.#run(partition, async () => {
        for (const [key, { at }] of partition.receipts) {
          if (at < before.receipts.getTime()) partition.receipts.delete(key);
        }
        const cut = partition.log.findLast((entry) => entry.at < before.changes.getTime());
        if (!cut) return;
        partition.oldest = cut.position;
        partition.log = partition.log.filter((entry) => entry.position > cut.position);
        for (const [key, record] of partition.records) {
          if (record.value || record.position > cut.position) continue;
          partition.floor = Math.max(partition.floor, record.revision);
          partition.records.delete(key);
        }
      });
    }
  }

  async resetAfterRestore(): Promise<void> {
    for (const partition of this.#partitions.values()) {
      await this.#run(partition, async () => {
        partition.epoch = randomUUID();
        partition.floor += revisionStep;
        for (const record of partition.records.values()) record.revision += revisionStep;
      });
    }
    for (const listener of this.#listeners) listener(null, null);
  }
}
