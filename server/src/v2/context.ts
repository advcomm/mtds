import type { Env } from '../config/env.js';
import type { JwtVerifyOptions } from '../auth/jwt.js';
import type { NotificationHub } from '../notification/hub.js';
import type { Logger } from '../observability/logger.js';
import type { PgPool } from '../postgres/pool.js';
import type { MutationProcessor } from '../mutation/processor.js';
import type { AuthContext } from '../http/auth-context.js';

export interface V2HandlerContext {
  env: Env;
  pool: PgPool;
  hub: NotificationHub;
  logger: Logger;
  jwt: JwtVerifyOptions;
  processor: MutationProcessor;
  /** Shared in-memory replica last_seen / retired groundwork. */
  replicas: ReplicaRegistry;
}

export interface ReplicaState {
  replicaId: string;
  tid: string;
  lastSeenAt: number;
  retiredAt?: number;
}

/** Process-local replica heartbeat / retire tracking (table groundwork OK). */
export class ReplicaRegistry {
  private readonly byKey = new Map<string, ReplicaState>();

  private key(tid: string, replicaId: string): string {
    return `${tid}\0${replicaId}`;
  }

  heartbeat(tid: string, replicaId: string, at = Date.now()): ReplicaState {
    const k = this.key(tid, replicaId);
    const state: ReplicaState = {
      replicaId,
      tid,
      lastSeenAt: at,
    };
    this.byKey.set(k, state);
    return state;
  }

  retire(tid: string, replicaId: string, at = Date.now()): ReplicaState {
    const k = this.key(tid, replicaId);
    const existing = this.byKey.get(k);
    const state: ReplicaState = {
      replicaId,
      tid,
      lastSeenAt: existing?.lastSeenAt ?? at,
      retiredAt: at,
    };
    this.byKey.set(k, state);
    return state;
  }

  get(tid: string, replicaId: string): ReplicaState | undefined {
    return this.byKey.get(this.key(tid, replicaId));
  }
}

export type AuthedHandler = (
  ctx: V2HandlerContext,
  auth: AuthContext,
  req: import('node:http').IncomingMessage,
  res: import('node:http').ServerResponse,
  params: Record<string, string>,
  url: URL,
) => Promise<void>;
