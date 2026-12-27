import { isObject, isRecordId } from './json.ts';
import type { JsonObject, Operation, Session, Write } from './types.ts';
import { Refusal } from './types.ts';

/** An edit as `RecordEdits` of the Dart package `headwater_sync` sends it. */
export interface RecordEdit {
  kind: 'create' | 'change' | 'remove';
  id: string;
  /** The fields that changed. A field that is gone is `null`. */
  fields: JsonObject;
}

export interface RecordEditsOptions<S extends Session, Db> {
  collection: string;

  /** The fields that devices may set. Others are refused. */
  fields: readonly string[];

  /** Whether this user may make this edit. Without it, every session may. */
  mayEdit?(session: S, edit: RecordEdit): boolean | Promise<boolean>;

  /**
   * Checks the record as it would be saved, or changes it. Use `write.refuse` if
   * it is not valid. `before` is `null` for a new record.
   */
  check?(
    value: JsonObject,
    before: JsonObject | null,
    write: Write<S, Db>,
  ): JsonObject | void | Promise<JsonObject | void>;

  /** Returns the ID for a new record. Without it, the device's ID is kept. */
  assignId?(id: string): string;

  /** The field that holds the ID. The default is `id`. */
  idField?: string;
}

/**
 * Lets devices add, change and remove the records of a collection. An edit of a
 * record that changed since is reported as a conflict.
 */
export function recordEdits<S extends Session, Db>(
  options: RecordEditsOptions<S, Db>,
): Operation<S, Db, RecordEdit> {
  const { collection, mayEdit, check, assignId, idField = 'id' } = options;
  const allowed = new Set([...options.fields, idField]);
  return {
    parse(input) {
      const { kind, id, fields } = input;
      if (
        (kind !== 'create' && kind !== 'change' && kind !== 'remove') ||
        !isRecordId(id) ||
        !isObject(fields) ||
        !Object.keys(fields).every((name) => allowed.has(name)) ||
        (idField in fields && fields[idField] !== id)
      ) {
        throw new Refusal('invalid_input');
      }
      return { kind, id, fields };
    },
    ...(mayEdit && { mayRun: mayEdit }),
    async run(edit, write) {
      write.requireBase(collection, edit.id);
      if (edit.kind === 'remove') return write.remove(collection, edit.id);
      const before = await write.get(collection, edit.id);
      let id = edit.id;
      if (edit.kind === 'change') {
        if (!before) write.refuse('not_found');
      } else if (assignId) {
        id = assignId(edit.id);
        if (id !== edit.id) write.assignId(collection, edit.id, id);
      }
      const value = { ...before, ...edit.fields, [idField]: id };
      write.put(collection, id, (await check?.(value, before, write)) ?? value);
    },
  };
}
