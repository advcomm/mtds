import type { Logger } from '../observability/logger.js';
import type { PgPool } from '../postgres/pool.js';
import { withTransaction } from '../postgres/pool.js';
import type {
  MutationAckMessage,
  MutationMessage,
} from '../protocol/messages.js';
import { appendCommit, type StreamOperation } from '../v3/commit_log.js';
import { applyOneMutationInTxn } from './apply.js';

export interface MutationProcessorOptions {
  pool: PgPool;
  logger: Logger;
}

export class MutationProcessor {
  constructor(private readonly options: MutationProcessorOptions) {}

  /**
   * Apply a single mutation. ACK is returned only after COMMIT.
   * One mutation ⇒ one PG transaction ⇒ one v3 commit (single op).
   */
  async process(
    tenantId: string,
    message: MutationMessage,
  ): Promise<MutationAckMessage> {
    const acks = await this.processBatch(tenantId, [message]);
    return acks[0]!;
  }

  /**
   * Apply an ordered batch inside **one** PostgreSQL transaction.
   * All newly committed ops share a single authoritative v3 commit
   * (multi-table / multi-row atomicity for the client batch).
   *
   * Duplicate / in_progress / conflict results are returned per mutation
   * without adding to the shared commit. If *no* new ops commit, no
   * commit_log row is written.
   */
  async processBatch(
    tenantId: string,
    messages: MutationMessage[],
  ): Promise<MutationAckMessage[]> {
    if (messages.length === 0) return [];

    const log = this.options.logger.child({
      tenant: tenantId,
      batch_size: messages.length,
    });

    try {
      return await withTransaction(this.options.pool, async (client) => {
        const acks: MutationAckMessage[] = [];
        const streamOps: StreamOperation[] = [];

        for (const message of messages) {
          const result = await applyOneMutationInTxn(
            client,
            tenantId,
            message,
            { deferStreamCommit: true },
          );
          acks.push(result.ack);
          if (result.kind === 'ack' && result.streamOp) {
            streamOps.push(result.streamOp);
          }
        }

        if (streamOps.length > 0) {
          const commit = await appendCommit(client, tenantId, streamOps);
          log.info('Mutation batch committed', {
            commit_seq: commit.commitSeq.toString(),
            operation_count: streamOps.length,
          });
        }

        return acks;
      });
    } catch (err) {
      log.error('Mutation batch failed', {
        error: err instanceof Error ? err.message : String(err),
      });
      return messages.map((message) => ({
        type: 'mutation_ack' as const,
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'rejected' as const,
        code: 'mutation_failed',
        message: err instanceof Error ? err.message : 'mutation failed',
      }));
    }
  }
}
