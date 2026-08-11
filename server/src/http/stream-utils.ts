import { randomUUID } from 'node:crypto';
import type { ServerResponse } from 'node:http';

/**
 * Write one NDJSON frame with backpressure.
 * If `res.write` returns false, waits for the `drain` event before resolving.
 */
export async function writeNdjsonFrame(
  res: ServerResponse,
  frame: unknown,
): Promise<void> {
  const line = `${JSON.stringify(frame)}\n`;
  const ok = res.write(line);
  if (ok) return;
  await new Promise<void>((resolve, reject) => {
    const onDrain = () => {
      cleanup();
      resolve();
    };
    const onError = (err: Error) => {
      cleanup();
      reject(err);
    };
    const onClose = () => {
      cleanup();
      reject(new Error('response closed before drain'));
    };
    const cleanup = () => {
      res.off('drain', onDrain);
      res.off('error', onError);
      res.off('close', onClose);
    };
    res.once('drain', onDrain);
    res.once('error', onError);
    res.once('close', onClose);
  });
}

export function generateRequestId(): string {
  return randomUUID();
}

/** Read the full request body up to `maxBytes`; rejects if larger. */
export async function readRequestBody(
  req: NodeJS.ReadableStream & { headers?: { 'content-length'?: string } },
  maxBytes: number,
): Promise<Buffer> {
  const contentLength = req.headers?.['content-length'];
  if (contentLength !== undefined) {
    const n = Number(contentLength);
    if (Number.isFinite(n) && n > maxBytes) {
      throw new BodyTooLargeError(maxBytes);
    }
  }

  const chunks: Buffer[] = [];
  let total = 0;
  for await (const chunk of req) {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    total += buf.length;
    if (total > maxBytes) {
      throw new BodyTooLargeError(maxBytes);
    }
    chunks.push(buf);
  }
  return Buffer.concat(chunks, total);
}

export class BodyTooLargeError extends Error {
  constructor(readonly maxBytes: number) {
    super(`request body exceeds ${maxBytes} bytes`);
    this.name = 'BodyTooLargeError';
  }
}
