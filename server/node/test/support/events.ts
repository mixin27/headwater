/** Reads the events of a stream one by one. */
export class EventReader {
  readonly #abort: AbortController;
  readonly #reader: ReadableStreamDefaultReader<string>;
  #text = '';

  private constructor(body: ReadableStream<Uint8Array>, abort: AbortController) {
    this.#abort = abort;
    this.#reader = body
      .pipeThrough(new TextDecoderStream() as ReadableWritablePair<string, Uint8Array>)
      .getReader();
  }

  static async open(url: string, headers: Record<string, string>): Promise<EventReader> {
    const abort = new AbortController();
    const response = await fetch(url, { headers, signal: abort.signal });
    if (!response.ok) throw new Error(`Status ${response.status}`);
    return new EventReader(response.body as ReadableStream<Uint8Array>, abort);
  }

  /** The next event, or `{ event: 'end' }`. Fails after five seconds. */
  async next(): Promise<{ event: string; data: unknown }> {
    const timeout = AbortSignal.timeout(5000);
    const late = new Promise<never>((_, reject) =>
      timeout.addEventListener('abort', () => reject(new Error('No event came.'))),
    );
    for (;;) {
      const end = this.#text.indexOf('\n\n');
      if (end >= 0) {
        const block = this.#text.slice(0, end);
        this.#text = this.#text.slice(end + 2);
        if (block.startsWith(':')) continue;
        const [, event, data] = /^event: (.*)\ndata: (.*)$/.exec(block)!;
        return { event: event!, data: JSON.parse(data!) };
      }
      const { done, value } = await Promise.race([this.#reader.read(), late]);
      if (done) return { event: 'end', data: null };
      this.#text += value;
    }
  }

  async close(): Promise<void> {
    this.#abort.abort();
    await this.#reader.cancel().catch(() => {});
  }
}
