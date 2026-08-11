import { randomUUID } from 'node:crypto';
import { signToken } from './test_client.js';

export const V2_JSON = 'application/vnd.mtds.v2+json';
export const V2_NDJSON = 'application/vnd.mtds.v2+ndjson';

export interface V2HttpClientOptions {
  baseUrl: string;
  replicaId?: string;
  tid: string;
}

/**
 * Minimal HTTP V2 client for integration tests (TCP path).
 * Transport correctness through HAProxy/HTTP3 is covered separately in docker tests.
 */
export class V2HttpClient {
  readonly replicaId: string;
  readonly tid: string;
  private token: string | null = null;

  constructor(private readonly options: V2HttpClientOptions) {
    this.replicaId = options.replicaId ?? randomUUID();
    this.tid = options.tid;
  }

  async authenticate(): Promise<void> {
    this.token = await signToken(this.tid);
  }

  /** Current bearer token after [authenticate], for adversarial header tests. */
  get accessToken(): string {
    if (!this.token) throw new Error('authenticate() before reading token');
    return this.token;
  }

  private headers(extra?: Record<string, string>): Record<string, string> {
    if (!this.token) {
      throw new Error('authenticate() before V2 requests');
    }
    return {
      authorization: `Bearer ${this.token}`,
      'x-mtds-protocol': '2',
      'x-mtds-replica-id': this.replicaId,
      'x-mtds-request-id': randomUUID(),
      accept: V2_JSON,
      ...extra,
    };
  }

  async getJson(path: string): Promise<{ status: number; body: unknown; headers: Headers }> {
    const res = await fetch(`${this.options.baseUrl}${path}`, {
      method: 'GET',
      headers: this.headers(),
    });
    const text = await res.text();
    let body: unknown = null;
    if (text) {
      try {
        body = JSON.parse(text);
      } catch {
        body = text;
      }
    }
    return { status: res.status, body, headers: res.headers };
  }

  async postJson(
    path: string,
    payload: unknown,
  ): Promise<{ status: number; body: unknown; headers: Headers }> {
    const res = await fetch(`${this.options.baseUrl}${path}`, {
      method: 'POST',
      headers: this.headers({
        'content-type': V2_JSON,
      }),
      body: JSON.stringify(payload),
    });
    const text = await res.text();
    let body: unknown = null;
    if (text) {
      try {
        body = JSON.parse(text);
      } catch {
        body = text;
      }
    }
    return { status: res.status, body, headers: res.headers };
  }

  /** Read NDJSON stream until predicate or timeout. */
  async readNdjson(
    path: string,
    options: {
      maxFrames?: number;
      timeoutMs?: number;
      until?: (frame: Record<string, unknown>) => boolean;
    } = {},
  ): Promise<Record<string, unknown>[]> {
    const controller = new AbortController();
    const timer = setTimeout(
      () => controller.abort(),
      options.timeoutMs ?? 8_000,
    );
    try {
      const res = await fetch(`${this.options.baseUrl}${path}`, {
        method: 'GET',
        headers: this.headers({ accept: V2_NDJSON }),
        signal: controller.signal,
      });
      if (!res.ok || !res.body) {
        throw new Error(`NDJSON open failed: ${res.status}`);
      }

      const frames: Record<string, unknown>[] = [];
      const reader = res.body.getReader();
      const decoder = new TextDecoder();
      let buffer = '';
      const max = options.maxFrames ?? 50;

      while (frames.length < max) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        const lines = buffer.split('\n');
        buffer = lines.pop() ?? '';
        for (const line of lines) {
          const trimmed = line.trim();
          if (!trimmed) continue;
          const frame = JSON.parse(trimmed) as Record<string, unknown>;
          frames.push(frame);
          if (options.until?.(frame)) {
            await reader.cancel();
            return frames;
          }
          if (frames.length >= max) {
            await reader.cancel();
            return frames;
          }
        }
      }
      return frames;
    } finally {
      clearTimeout(timer);
    }
  }
}
