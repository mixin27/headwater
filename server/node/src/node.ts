import type { IncomingMessage, ServerResponse } from 'node:http';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import type { ReadableStream } from 'node:stream/web';

/**
 * Connects a {@link SyncServer} to `node:http`, Express or Connect. Requests for
 * other paths go to `next`, or get the status 404 without one.
 */
export function nodeHandler(sync: {
  handle(request: Request): Promise<Response | null>;
}): (request: IncomingMessage, response: ServerResponse, next?: (error?: unknown) => void) => void {
  return (incoming, outgoing, next) => {
    const run = async () => {
      const response = await sync.handle(toRequest(incoming));
      if (!response) {
        if (next) return next();
        outgoing.writeHead(404).end();
        return;
      }
      outgoing.writeHead(response.status, Object.fromEntries(response.headers));
      if (!response.body) return void outgoing.end();
      // A stream has to show at once that it is open.
      outgoing.flushHeaders();
      await pipeline(Readable.fromWeb(response.body as ReadableStream), outgoing);
    };
    run().catch((error) => {
      if (outgoing.destroyed) return;
      // The device went away, or the answer broke off.
      if (outgoing.headersSent) return void outgoing.destroy();
      if (next) return next(error);
      outgoing.writeHead(500).end();
    });
  };
}

function toRequest(incoming: IncomingMessage & { originalUrl?: string; body?: unknown }): Request {
  const headers = new Headers();
  for (const [name, value] of Object.entries(incoming.headers)) {
    for (const each of Array.isArray(value) ? value : [value ?? '']) headers.append(name, each);
  }
  const method = incoming.method ?? 'GET';
  // The name of the host comes from the device, and nothing depends on it.
  const url = new URL('http://localhost');
  const [path = '/', ...query] = (incoming.originalUrl ?? incoming.url ?? '/').split('?');
  url.pathname = path;
  url.search = query.join('?');
  if (method === 'GET' || method === 'HEAD') return new Request(url, { method, headers });
  // `express.json()` has read the body already.
  const isRead = incoming.readableEnded && incoming.body !== undefined;
  if (isRead) headers.delete('content-length');
  return new Request(url, {
    method,
    headers,
    body: isRead ? JSON.stringify(incoming.body) : Readable.toWeb(incoming),
    duplex: 'half',
  } as RequestInit);
}
