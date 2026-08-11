import { randomUUID } from 'node:crypto';
import { signToken } from './test_client.js';
import { V2HttpClient, V2_JSON } from './v2_http_client.js';

export const V3_JSON = 'application/vnd.mtds.v3+json';

/**
 * Minimal HTTP V3 client for opaque-cursor pull/snapshot tests.
 * Mutations still go through the v2 client/path.
 */
export class V3HttpClient {
  readonly replicaId: string;
  readonly tid: string;
  private token: string | null = null;
  readonly v2: V2HttpClient;

  constructor(options: { baseUrl: string; replicaId?: string; tid: string }) {
    this.replicaId = options.replicaId ?? randomUUID();
    this.tid = options.tid;
    this.v2 = new V2HttpClient({
      baseUrl: options.baseUrl,
      replicaId: this.replicaId,
      tid: this.tid,
    });
    this._baseUrl = options.baseUrl;
  }

  private readonly _baseUrl: string;

  async authenticate(): Promise<void> {
    this.token = await signToken(this.tid);
    await this.v2.authenticate();
  }

  private headers(extra?: Record<string, string>): Record<string, string> {
    if (!this.token) throw new Error('authenticate() before V3 requests');
    return {
      authorization: `Bearer ${this.token}`,
      'x-mtds-protocol': '3',
      'x-mtds-replica-id': this.replicaId,
      'x-mtds-request-id': randomUUID(),
      accept: V3_JSON,
      'content-type': V3_JSON,
      ...extra,
    };
  }

  async pull(body: {
    cursor?: string | null;
    subscriptionId?: string;
    maxBytes?: number;
    maxTransactions?: number;
  }): Promise<{ status: number; body: unknown }> {
    const res = await fetch(`${this._baseUrl}/mtds/v3/replicate/pull`, {
      method: 'POST',
      headers: this.headers(),
      body: JSON.stringify(body),
    });
    const text = await res.text();
    let parsed: unknown = null;
    if (text) {
      try {
        parsed = JSON.parse(text);
      } catch {
        parsed = text;
      }
    }
    return { status: res.status, body: parsed };
  }

  async snapshot(body: {
    subscriptionId?: string;
    tables?: string[];
  } = {}): Promise<{ status: number; body: unknown }> {
    const res = await fetch(`${this._baseUrl}/mtds/v3/replicate/snapshot`, {
      method: 'POST',
      headers: this.headers(),
      body: JSON.stringify(body),
    });
    const text = await res.text();
    let parsed: unknown = null;
    if (text) {
      try {
        parsed = JSON.parse(text);
      } catch {
        parsed = text;
      }
    }
    return { status: res.status, body: parsed };
  }

  /** Convenience: submit v2 mutations (batched → one v3 commit). */
  async mutate(mutations: unknown[]): Promise<{ status: number; body: unknown }> {
    return this.v2.postJson('/mtds/v2/mutations', {
      replicaId: this.replicaId,
      fromMutationSeq: (mutations[0] as { mutationSeq?: number })?.mutationSeq,
      mutations,
    });
  }
}

export { V2_JSON };
