import type { Env } from '../config/env.js';
import type { JwtVerifyOptions } from '../auth/jwt.js';
import type { NotificationHub } from '../notification/hub.js';
import type { Logger } from '../observability/logger.js';
import type { PgPool } from '../postgres/pool.js';
import type { MutationProcessor } from '../mutation/processor.js';
import type { ReplicaRegistry } from '../v2/context.js';

/** Shared handler context for /mtds/v3/* routes. */
export interface V3HandlerContext {
  env: Env;
  pool: PgPool;
  hub: NotificationHub;
  logger: Logger;
  jwt: JwtVerifyOptions;
  processor: MutationProcessor;
  replicas: ReplicaRegistry;
}
