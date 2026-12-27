import type { SyncStore } from './store.ts';
import type { Session } from './types.ts';

interface Options<S extends Session> {
  store: SyncStore<unknown>;
  interval: number;
  isCurrent(request: Request, session: S, feeds: readonly string[]): Promise<boolean>;
  collectionsOf(feed: string): readonly string[];
  onError(error: unknown): void;
}

interface Stream {
  partition: string;
  feeds: readonly string[];
  changed(feeds: readonly string[]): void;
  end(): void;
}

/** How often a stream shows that it is alive, and access is checked again. */
const heartbeat = 25_000;

/** Tells devices that something changed. */
export class ChangeStreams<S extends Session> {
  readonly #options: Options<S>;
  readonly #streams = new Set<Stream>();
  #listening: Promise<() => Promise<void>> | null = null;
  #isClosed = false;

  constructor(options: Options<S>) {
    this.#options = options;
  }

  async open(request: Request, session: S, feeds: readonly string[]): Promise<Response> {
    if (this.#isClosed) throw new Error('The server is closed.');
    // Before the device hears that it is ready, so that no change is missed.
    await this.#listen();
    const encoder = new TextEncoder();
    const { interval, isCurrent, onError } = this.#options;
    const waiting = new Set<string>();
    let timer: NodeJS.Timeout | undefined;
    let stream: Stream;
    let release = () => {};

    const body = new ReadableStream<Uint8Array>({
      start: (controller) => {
        const send = (text: string) => controller.enqueue(encoder.encode(text));
        const flush = () => {
          timer = undefined;
          // A device that does not read gets one hint later instead of many.
          if (waiting.size === 0 || (controller.desiredSize ?? 0) <= 0) return;
          send(`event: changed\ndata: ${JSON.stringify({ feeds: [...waiting] })}\n\n`);
          waiting.clear();
          timer = setTimeout(flush, interval);
        };
        const beat = setInterval(() => {
          if ((controller.desiredSize ?? 0) <= 0) return stream.end();
          send(':\n\n');
          if (!timer) flush();
          isCurrent(request, session, feeds).then(
            (isStill) => isStill || stream.end(),
            (error) => {
              // Nobody is signed in, or it cannot be checked.
              if (!('status' in Object(error))) onError(error);
              stream.end();
            },
          );
        }, heartbeat);
        release = () => {
          release = () => {};
          clearTimeout(timer);
          clearInterval(beat);
          this.#streams.delete(stream);
        };
        stream = {
          partition: session.partition,
          feeds,
          changed(names) {
            for (const name of names) waiting.add(name);
            if (!timer) flush();
          },
          end() {
            release();
            try {
              controller.close();
            } catch {
              // The device closed it first.
            }
          },
        };
        this.#streams.add(stream);
        send('event: ready\ndata: {}\n\n');
      },
      cancel: () => release(),
    }, new CountQueuingStrategy({ highWaterMark: 16 }));
    return new Response(body, {
      headers: {
        'content-type': 'text/event-stream',
        'cache-control': 'no-store, no-transform',
        'x-accel-buffering': 'no',
      },
    });
  }

  #listen(): Promise<unknown> {
    this.#listening ??= this.#options.store
      .listen((partition, collections) => {
        for (const stream of [...this.#streams]) {
          if (partition !== null && partition !== stream.partition) continue;
          const feeds = stream.feeds.filter(
            (feed) =>
              !collections ||
              this.#options.collectionsOf(feed).some((name) => collections.includes(name)),
          );
          if (feeds.length > 0) stream.changed(feeds);
        }
      })
      .catch((error) => {
        this.#listening = null;
        throw error;
      });
    return this.#listening;
  }

  async close(): Promise<void> {
    this.#isClosed = true;
    for (const stream of [...this.#streams]) stream.end();
    const stop = await this.#listening?.catch(() => null);
    this.#listening = null;
    await stop?.();
  }
}
