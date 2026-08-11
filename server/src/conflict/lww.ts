import type {
  ConflictDecision,
  ConflictPolicy,
  CurrentRowState,
  IncomingMutation,
} from './policies.js';

/**
 * Last-write-wins for live upserts; remove-wins for deletions.
 * A stale upsert must not resurrect a row deleted at a newer version.
 */
export class LwwRemoveWinsPolicy implements ConflictPolicy {
  readonly name = 'lww_remove_wins';

  decide(
    current: CurrentRowState | null,
    incoming: IncomingMutation,
  ): ConflictDecision {
    if (!current) {
      return { action: 'apply', reason: 'no_existing_row' };
    }

    if (incoming.operation === 'delete') {
      return { action: 'apply', reason: 'remove_wins_delete' };
    }

    // upsert
    if (current.deleted) {
      if (incoming.baseVersion < current.version) {
        return {
          action: 'reject',
          reason: 'stale_upsert_cannot_resurrect_delete',
          code: 'remove_wins',
        };
      }
      // Equal/newer base against a delete is still remove-wins in V1 unless
      // an explicit resurrection operation is introduced later.
      return {
        action: 'reject',
        reason: 'remove_wins_blocks_resurrection',
        code: 'remove_wins',
      };
    }

    // Live row: accept mutation (server allocates new version = LWW by arrival).
    return { action: 'apply', reason: 'lww_upsert' };
  }
}

export const lwwRemoveWins = new LwwRemoveWinsPolicy();
