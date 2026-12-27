import { createHash } from 'node:crypto';
import type { JsonObject } from './types.ts';

const maxDepth = 200;

export function isObject(value: unknown): value is JsonObject {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/** Whether `value` can be a name or the ID of a write. */
export function isName(value: unknown): value is string {
  return typeof value === 'string' && /^[^\u0000-\u001f]{1,128}$/.test(value);
}

export function isRecordId(value: unknown): value is string {
  return typeof value === 'string' && /^[^\u0000]{1,256}$/.test(value);
}

/** Text that is equal for equal JSON, whatever the order of the fields. */
function canonical(value: unknown, depth = 0): string {
  if (depth > maxDepth) throw new RangeError('The JSON is nested too deeply.');
  const next = (inner: unknown) => canonical(inner, depth + 1);
  if (Array.isArray(value)) return `[${value.map(next).join()}]`;
  if (!isObject(value)) return JSON.stringify(value) ?? 'null';
  const fields = Object.keys(value).sort();
  return `{${fields.map((name) => `${JSON.stringify(name)}:${next(value[name])}`).join()}}`;
}

export function digestOf(value: unknown): string {
  return createHash('sha256').update(canonical(value)).digest('base64url');
}
