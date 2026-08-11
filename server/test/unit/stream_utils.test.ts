import { EventEmitter } from 'node:events';
import { describe, expect, it } from 'vitest';
import type { ServerResponse } from 'node:http';
import {
  generateRequestId,
  writeNdjsonFrame,
} from '../../src/http/stream-utils.js';

function mockResponse(opts?: {
  writeReturns?: boolean[];
}): ServerResponse & { chunks: string[] } {
  const chunks: string[] = [];
  const writeReturns = opts?.writeReturns ?? [true];
  let writeIdx = 0;
  const ee = new EventEmitter();
  const res = ee as unknown as ServerResponse & {
    chunks: string[];
    write: (chunk: string) => boolean;
    writableEnded: boolean;
  };
  res.chunks = chunks;
  res.writableEnded = false;
  res.write = (chunk: string) => {
    chunks.push(chunk);
    const ret = writeReturns[Math.min(writeIdx, writeReturns.length - 1)]!;
    writeIdx += 1;
    return ret;
  };
  return res;
}

describe('stream-utils', () => {
  it('generateRequestId returns uuid-like string', () => {
    const id = generateRequestId();
    expect(id).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i,
    );
  });

  it('writeNdjsonFrame writes one JSON line', async () => {
    const res = mockResponse();
    await writeNdjsonFrame(res, { type: 'heartbeat', serverVersion: 1 });
    expect(res.chunks).toHaveLength(1);
    expect(res.chunks[0]).toBe('{"type":"heartbeat","serverVersion":1}\n');
  });

  it('writeNdjsonFrame awaits drain when write returns false', async () => {
    const res = mockResponse({ writeReturns: [false] });
    let drained = false;
    const pending = writeNdjsonFrame(res, { type: 'ping' });
    // Resolve after microtask so the drain listener is attached.
    await Promise.resolve();
    expect(drained).toBe(false);
    queueMicrotask(() => {
      drained = true;
      res.emit('drain');
    });
    await pending;
    expect(drained).toBe(true);
    expect(res.chunks[0]).toContain('"type":"ping"');
  });
});
