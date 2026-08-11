import { randomUUID } from 'node:crypto';
import type { WebSocket } from 'ws';
import { AuthError, verifyAccessToken, type JwtVerifyOptions } from '../auth/jwt.js';
import type { Env } from '../config/env.js';
import { MutationProcessor } from '../mutation/processor.js';
import type { NotificationHub } from '../notification/hub.js';
import type { Logger } from '../observability/logger.js';
import { metrics } from '../observability/metrics.js';
import type { PgPool } from '../postgres/pool.js';
import {
  PROTOCOL_VERSION,
  type ProtocolMessage,
  type ServerMessage,
} from '../protocol/messages.js';
import {
  parseClientMessage,
  ProtocolValidationError,
} from '../protocol/validate.js';
import { pullChanges } from '../replication/pull.js';
import { chunkRows, takeSnapshot } from '../replication/snapshot.js';
import { SchemaError, schemaRegistry } from '../schema/registry.js';

export interface ConnectionContext {
  ws: WebSocket;
  pool: PgPool;
  env: Env;
  logger: Logger;
  hub: NotificationHub;
  jwt: JwtVerifyOptions;
  initialToken?: string;
}

type State =
  | { phase: 'awaiting_auth' }
  | { phase: 'awaiting_hello'; tid: string }
  | {
      phase: 'ready';
      tid: string;
      replicaId: string;
    };

export class MtdsConnection {
  readonly connectionId = randomUUID();
  private state: State = { phase: 'awaiting_auth' };
  private closed = false;
  private readonly processor: MutationProcessor;
  private readonly log: Logger;

  constructor(private readonly ctx: ConnectionContext) {
    this.log = ctx.logger.child({ connection_id: this.connectionId });
    this.processor = new MutationProcessor({
      pool: ctx.pool,
      logger: this.log,
    });
  }

  async start(): Promise<void> {
    metrics.activeWebSockets += 1;

    const pending: Array<{ data: WebSocket.RawData; isBinary: boolean }> = [];
    let readyForMessages = false;

    this.ctx.ws.on('message', (data, isBinary) => {
      if (!readyForMessages) {
        pending.push({ data, isBinary });
        return;
      }
      void this.onMessage(data, isBinary);
    });
    this.ctx.ws.on('close', () => this.onClose());
    this.ctx.ws.on('error', (err) => {
      this.log.warn('WebSocket error', { error: err.message });
    });

    if (this.ctx.initialToken) {
      try {
        const claims = await verifyAccessToken(this.ctx.initialToken, this.ctx.jwt);
        this.state = { phase: 'awaiting_hello', tid: claims.tid };
        this.log.info('Authenticated via query token', { tenant: claims.tid });
      } catch (err) {
        metrics.authFailures += 1;
        this.sendError(
          'auth_failed',
          err instanceof Error ? err.message : 'auth failed',
          true,
        );
        this.ctx.ws.close(4401, 'auth_failed');
        return;
      }
    }

    readyForMessages = true;
    for (const item of pending) {
      void this.onMessage(item.data, item.isBinary);
    }
  }

  private async onMessage(data: WebSocket.RawData, isBinary: boolean): Promise<void> {
    if (this.closed) return;
    if (isBinary) {
      this.sendError('invalid_message', 'binary frames are not supported');
      return;
    }

    const text = typeof data === 'string' ? data : data.toString('utf8');
    try {
      const msg = parseClientMessage(text, this.ctx.env.MTDS_MAX_MESSAGE_BYTES);

      switch (msg.type) {
        case 'hello':
          await this.handleHello(msg.replicaId, msg.tid, msg.protocolVersion);
          break;
        case 'auth_refresh':
          await this.handleAuthRefresh(msg.token);
          break;
        case 'mutation':
          await this.handleMutation(msg);
          break;
        case 'sync_request':
          await this.handleSync(msg.table, msg.cursor, msg.schemaHash);
          break;
        case 'snapshot_request':
          await this.handleSnapshot(msg.table, msg.schemaHash);
          break;
        case 'ping':
          this.send({ type: 'pong', nonce: msg.nonce });
          break;
        default:
          this.sendError('unknown_type', 'unsupported message type');
      }
    } catch (err) {
      if (err instanceof ProtocolValidationError) {
        this.sendError('invalid_message', err.message);
        return;
      }
      this.log.error('Unhandled message error', {
        error: err instanceof Error ? err.message : String(err),
      });
      this.sendError('internal_error', 'internal error');
    }
  }

  private async handleAuthRefresh(token: string): Promise<void> {
    try {
      const claims = await verifyAccessToken(token, this.ctx.jwt);
      if (this.state.phase === 'awaiting_auth') {
        this.state = { phase: 'awaiting_hello', tid: claims.tid };
        this.log.info('Authenticated via auth_refresh', { tenant: claims.tid });
        return;
      }
      const currentTid =
        this.state.phase === 'awaiting_hello' || this.state.phase === 'ready'
          ? this.state.tid
          : null;
      if (currentTid && claims.tid !== currentTid) {
        this.sendError('tenant_binding', 'tid changed on refresh', true);
        this.ctx.ws.close(4403, 'tenant_binding');
        return;
      }
      this.log.info('Token refreshed');
    } catch (err) {
      metrics.authFailures += 1;
      this.sendError(
        'auth_failed',
        err instanceof AuthError ? err.message : 'auth failed',
        true,
      );
      this.ctx.ws.close(4401, 'auth_failed');
    }
  }

  private async handleHello(
    replicaId: string,
    handshakeTid: string | undefined,
    protocolVersion: number,
  ): Promise<void> {
    if (this.state.phase === 'awaiting_auth') {
      this.sendError('unauthorized', 'authenticate before hello', true);
      this.ctx.ws.close(4401, 'unauthorized');
      return;
    }
    if (this.state.phase === 'ready') {
      this.sendError('invalid_state', 'hello already completed');
      return;
    }

    const tid = this.state.tid;
    if (handshakeTid && handshakeTid !== tid) {
      this.sendError('tenant_mismatch', 'handshake tid does not match JWT', true);
      this.ctx.ws.close(4403, 'tenant_mismatch');
      return;
    }
    if (protocolVersion !== PROTOCOL_VERSION) {
      this.sendError(
        'protocol_version',
        `unsupported protocolVersion ${protocolVersion}`,
        true,
      );
      this.ctx.ws.close(4400, 'protocol_version');
      return;
    }

    this.state = { phase: 'ready', tid, replicaId };
    metrics.connectedReplicas += 1;

    this.ctx.hub.register({
      connectionId: this.connectionId,
      tenantId: tid,
      send: (message) => this.send(message),
    });

    this.send({
      type: 'hello_ack',
      protocolVersion: PROTOCOL_VERSION,
      serverId: this.ctx.env.MTDS_SERVER_ID,
      tid,
      schemaHashes: schemaRegistry.allHashes(),
      capabilities: {
        syncBatchSize: this.ctx.env.MTDS_SYNC_BATCH_SIZE,
        snapshotBatchSize: this.ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
        maxMessageBytes: this.ctx.env.MTDS_MAX_MESSAGE_BYTES,
      },
    });
  }

  private async handleMutation(
    message: import('../protocol/messages.js').MutationMessage,
  ): Promise<void> {
    if (this.state.phase !== 'ready') {
      this.sendError('unauthorized', 'connection not ready');
      return;
    }
    if (message.replicaId !== this.state.replicaId) {
      this.sendError('replica_mismatch', 'replicaId does not match hello');
      return;
    }

    // ACK only after processor returns (post-COMMIT).
    const ack = await this.processor.process(this.state.tid, message);
    this.send(ack);
  }

  private async handleSync(
    table: string,
    cursor: number,
    schemaHash?: string,
  ): Promise<void> {
    if (this.state.phase !== 'ready') {
      this.sendError('unauthorized', 'connection not ready');
      return;
    }

    try {
      let current = cursor;
      for (;;) {
        const batch = await pullChanges({
          pool: this.ctx.pool,
          tenantId: this.state.tid,
          table,
          cursor: current,
          batchSize: this.ctx.env.MTDS_SYNC_BATCH_SIZE,
          schemaHash,
        });
        metrics.syncBatches += 1;
        if (batch.changes.length > 0) {
          this.send({
            type: 'change_batch',
            table,
            changes: batch.changes,
          });
          current = batch.cursor;
        }
        if (batch.exhausted) break;
      }
      this.send({ type: 'sync_complete', table, cursor: current });
    } catch (err) {
      if (err instanceof SchemaError) {
        metrics.schemaMismatches += 1;
        this.sendError(err.code, err.message);
        return;
      }
      throw err;
    }
  }

  private async handleSnapshot(table: string, schemaHash?: string): Promise<void> {
    if (this.state.phase !== 'ready') {
      this.sendError('unauthorized', 'connection not ready');
      return;
    }

    try {
      const snapshot = await takeSnapshot({
        pool: this.ctx.pool,
        tenantId: this.state.tid,
        table,
        batchSize: this.ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
        schemaHash,
      });

      this.send({
        type: 'snapshot_begin',
        table,
        cursor: snapshot.cursor,
      });

      for (const rows of chunkRows(
        snapshot.rows,
        this.ctx.env.MTDS_SNAPSHOT_BATCH_SIZE,
      )) {
        if (rows.length === 0 && snapshot.rows.length === 0) continue;
        if (rows.length === 0) continue;
        this.send({
          type: 'snapshot_batch',
          table,
          rows,
        });
      }

      this.send({
        type: 'snapshot_end',
        table,
        cursor: snapshot.cursor,
      });
    } catch (err) {
      if (err instanceof SchemaError) {
        metrics.schemaMismatches += 1;
        this.sendError(err.code, err.message);
        return;
      }
      throw err;
    }
  }

  private send(message: ServerMessage | ProtocolMessage): void {
    if (this.closed || this.ctx.ws.readyState !== this.ctx.ws.OPEN) return;
    const text = JSON.stringify(message);
    if (Buffer.byteLength(text, 'utf8') > this.ctx.env.MTDS_MAX_MESSAGE_BYTES) {
      this.log.error('Outbound message exceeds size limit', {
        type: (message as { type?: string }).type,
      });
      return;
    }
    this.ctx.ws.send(text);
  }

  private sendError(code: string, message: string, fatal = false): void {
    this.send({ type: 'error', code, message, fatal });
  }

  private onClose(): void {
    if (this.closed) return;
    this.closed = true;
    metrics.activeWebSockets = Math.max(0, metrics.activeWebSockets - 1);
    if (this.state.phase === 'ready') {
      metrics.connectedReplicas = Math.max(0, metrics.connectedReplicas - 1);
      this.ctx.hub.unregister(this.state.tid, this.connectionId);
    }
    this.log.info('Connection closed');
  }
}
