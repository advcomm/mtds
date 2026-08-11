import type { PgClient } from '../postgres/pool.js';
import type { MutationAckMessage, MutationMessage, RowKey } from '../protocol/messages.js';
import {
  type AllowedTable,
  SchemaError,
  schemaRegistry,
} from '../schema/registry.js';
import { lwwRemoveWins } from '../conflict/lww.js';
import { insertChangeLog } from '../replication/change_log.js';
import type { StreamOperation } from '../v3/commit_log.js';
import { claimOrLoadMutation, completeMutation } from './idempotency.js';
import { metrics } from '../observability/metrics.js';
import { parseHlc, type Hlc } from '../causal/hlc.js';
import { stampServerHlc } from '../causal/server_hlc.js';
import { loadEnv } from '../config/env.js';
import { fieldPolicyRegistry } from '../crdt/field_registry.js';
import { applyFieldMutation, encodeFieldState } from '../crdt/engine.js';
import {
  applyLifecycleOp,
  emptyLifecycle,
  encodeLifecycle,
  decodeLifecycle,
} from '../crdt/lifecycle.js';
import {
  loadRowCrdtMeta,
  upsertRowCrdtMeta,
  insertConflictAudit,
} from '../crdt/row_meta.js';
import {
  PolicyCapabilityError,
  POLICY_SEMANTICS_VERSION,
  isFieldPolicyName,
} from '../crdt/policies.js';
import { materializeMv } from '../crdt/mv_register.js';

function opIdOf(message: MutationMessage): string {
  return `${message.replicaId}:${message.mutationSeq}`;
}

function tryParseClientHlc(message: MutationMessage): Hlc | null {
  if (!message.hlc) return null;
  try {
    return parseHlc(message.hlc);
  } catch {
    return null;
  }
}

async function applyFieldChanges(
  client: PgClient,
  tenantId: string,
  table: AllowedTable,
  message: MutationMessage,
  serverHlc: Hlc,
  basePayload: Record<string, unknown>,
): Promise<{
  payload: Record<string, unknown>;
  fieldsMeta: Record<string, unknown>;
  rejected?: { code: string; message: string };
}> {
  const changes = message.fieldChanges ?? [];
  if (changes.length === 0) {
    return { payload: basePayload, fieldsMeta: {} };
  }

  const existing = await loadRowCrdtMeta(client, tenantId, table, message.key);
  const fieldsMeta: Record<string, unknown> = {
    ...(existing?.fields ?? {}),
  };
  const payload = { ...basePayload };

  for (const change of changes) {
    const policy = fieldPolicyRegistry.policyFor(table, change.field);
    if (
      change.expectedPolicy &&
      change.expectedPolicy !== policy &&
      isFieldPolicyName(change.expectedPolicy)
    ) {
      // Client expected policy differs from authoritative registry.
      metrics.policyVersionMismatches += 1;
      return {
        payload,
        fieldsMeta,
        rejected: {
          code: 'POLICY_VERSION_MISMATCH',
          message: `Expected policy ${change.expectedPolicy} but server uses ${policy} for ${table}.${change.field}`,
        },
      };
    }
    if (
      change.expectedPolicyVersion != null &&
      change.expectedPolicyVersion !== fieldPolicyRegistry.policyVersion(table)
    ) {
      metrics.policyVersionMismatches += 1;
      return {
        payload,
        fieldsMeta,
        rejected: {
          code: 'POLICY_VERSION_MISMATCH',
          message: `Policy version mismatch for ${table}`,
        },
      };
    }

    try {
      const result = applyFieldMutation(fieldsMeta[change.field] ?? null, {
        opId: opIdOf(message),
        deviceId: message.replicaId,
        deviceSeq: message.mutationSeq,
        deviceEpoch: message.deviceEpoch,
        hlc: serverHlc,
        causalContext: message.causalContext ?? {
          observed: change.observed,
        },
        table,
        field: change.field,
        policy,
        operation: change.operation,
        payload: {
          value: change.value,
          delta: change.delta,
          values: change.values,
          element: change.element,
          tag: change.tag,
          observedTags: change.observedTags,
          observedRemoves: change.observedRemoves,
          path: change.path,
          generation: change.generation,
          observed: change.observed ?? change.resolveOpIds,
          kind: change.kind,
        },
      });

      if (result.rejected) {
        if (policy === 'server_arbitrated') {
          metrics.serverArbitrationRejections += 1;
        }
        if (policy === 'server_state_machine') {
          metrics.stateMachineRejections += 1;
        }
        return {
          payload,
          fieldsMeta,
          rejected: result.rejected,
        };
      }

      fieldsMeta[change.field] = encodeFieldState(result.state);
      // Materialize into payload for ordinary SQL columns when scalar/array.
      if (
        policy === 'mv_register' &&
        result.state.policy === 'mv_register'
      ) {
        const mv = materializeMv(result.state);
        payload[change.field] = mv.hasConflict ? mv.values : mv.values[0];
        if (mv.hasConflict) {
          metrics.mvConflictsCreated += 1;
          await insertConflictAudit(client, {
            tenantId,
            tableName: table,
            primaryKey: message.key,
            fieldPath: change.field,
            policy,
            causalRelation: 'concurrent',
            ops: result.state.values,
            resultState: encodeFieldState(result.state),
            resolutionSource: 'mv_register',
          });
        } else if ((change.resolveOpIds?.length ?? 0) > 0) {
          metrics.mvConflictsResolved += 1;
        }
      } else if (
        policy === 'add_wins_or_set' ||
        policy === 'remove_wins_set'
      ) {
        metrics.orSetOps += 1;
        if (policy === 'remove_wins_set') {
          metrics.removeWinsResolutions += 1;
        }
        payload[change.field] = result.materialized;
      } else if (policy === 'g_counter' || policy === 'pn_counter') {
        metrics.counterOps += 1;
        payload[change.field] = result.materialized;
      } else if (policy === 'map_crdt') {
        payload[change.field] = result.materialized;
      } else if (policy === 'lww_register') {
        metrics.lwwConcurrentResolutions += 1;
        payload[change.field] = result.materialized;
      } else {
        payload[change.field] = result.materialized;
      }
    } catch (err) {
      if (err instanceof PolicyCapabilityError) {
        return {
          payload,
          fieldsMeta,
          rejected: { code: err.code, message: err.message },
        };
      }
      throw err;
    }
  }

  return { payload, fieldsMeta };
}

interface LoadedRow {
  version: number;
  deleted: boolean;
  data: Record<string, unknown>;
}

export function requireUuidKey(key: RowKey): string {
  const id = key.id;
  if (typeof id !== 'string') {
    throw new Error('row key must include string id');
  }
  return id;
}

export async function loadRow(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
): Promise<LoadedRow | null> {
  const result = await client.query(
    `SELECT * FROM ${table} WHERE tenant_id = $1 AND id = $2::uuid`,
    [tenantId, id],
  );
  const row = result.rows[0] as Record<string, unknown> | undefined;
  if (!row) return null;
  const version = Number(row.mtds_lastupdated_ts ?? 0);
  const deletedAt = row.mtds_deleted_at;
  return {
    version,
    deleted: deletedAt != null,
    data: row,
  };
}

export function stripMeta(row: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(row)) {
    if (k === 'tenant_id') continue;
    out[k] = v;
  }
  return out;
}

export async function applyUpsert(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
  payload: Record<string, unknown>,
  serverVersion: number,
): Promise<Record<string, unknown>> {
  if (table === 'customers') {
    const name = String(payload.name ?? '');
    const email = payload.email == null ? null : String(payload.email);
    const result = await client.query(
      `INSERT INTO customers (
         tenant_id, id, name, email, mtds_lastupdated_ts, mtds_deleted_at
       ) VALUES ($1, $2::uuid, $3, $4, $5, NULL)
       ON CONFLICT (tenant_id, id) DO UPDATE SET
         name = EXCLUDED.name,
         email = EXCLUDED.email,
         mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
         mtds_deleted_at = NULL
       RETURNING *`,
      [tenantId, id, name, email, serverVersion],
    );
    return stripMeta(result.rows[0] as Record<string, unknown>);
  }

  if (table === 'orders') {
    const customerId = String(payload.customer_id ?? '');
    const status = String(payload.status ?? 'open');
    const totalCents = Number(payload.total_cents ?? 0);
    const result = await client.query(
      `INSERT INTO orders (
         tenant_id, id, customer_id, status, total_cents,
         mtds_lastupdated_ts, mtds_deleted_at
       ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6, NULL)
       ON CONFLICT (tenant_id, id) DO UPDATE SET
         customer_id = EXCLUDED.customer_id,
         status = EXCLUDED.status,
         total_cents = EXCLUDED.total_cents,
         mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
         mtds_deleted_at = NULL
       RETURNING *`,
      [tenantId, id, customerId, status, totalCents, serverVersion],
    );
    return stripMeta(result.rows[0] as Record<string, unknown>);
  }

  const orderId = String(payload.order_id ?? '');
  const sku = String(payload.sku ?? '');
  const quantity = Number(payload.quantity ?? 1);
  const unitPriceCents = Number(payload.unit_price_cents ?? 0);
  const result = await client.query(
    `INSERT INTO order_items (
       tenant_id, id, order_id, sku, quantity, unit_price_cents,
       mtds_lastupdated_ts, mtds_deleted_at
     ) VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6, $7, NULL)
     ON CONFLICT (tenant_id, id) DO UPDATE SET
       order_id = EXCLUDED.order_id,
       sku = EXCLUDED.sku,
       quantity = EXCLUDED.quantity,
       unit_price_cents = EXCLUDED.unit_price_cents,
       mtds_lastupdated_ts = EXCLUDED.mtds_lastupdated_ts,
       mtds_deleted_at = NULL
     RETURNING *`,
    [tenantId, id, orderId, sku, quantity, unitPriceCents, serverVersion],
  );
  return stripMeta(result.rows[0] as Record<string, unknown>);
}

export async function applyDelete(
  client: PgClient,
  table: AllowedTable,
  tenantId: string,
  id: string,
  serverVersion: number,
): Promise<Record<string, unknown> | null> {
  const updated = await client.query(
    `UPDATE ${table}
     SET mtds_lastupdated_ts = $3,
         mtds_deleted_at = $3
     WHERE tenant_id = $1 AND id = $2::uuid
     RETURNING *`,
    [tenantId, id, serverVersion],
  );
  if ((updated.rowCount ?? 0) > 0) {
    return stripMeta(updated.rows[0] as Record<string, unknown>);
  }

  let insertSql: string;
  let params: unknown[];
  if (table === 'customers') {
    insertSql = `INSERT INTO customers (
        tenant_id, id, name, email, mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES ($1, $2::uuid, '', NULL, $3, $3) RETURNING *`;
    params = [tenantId, id, serverVersion];
  } else if (table === 'orders') {
    insertSql = `INSERT INTO orders (
        tenant_id, id, customer_id, status, total_cents,
        mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES (
        $1, $2::uuid, '00000000-0000-0000-0000-000000000000', 'deleted', 0, $3, $3
      ) RETURNING *`;
    params = [tenantId, id, serverVersion];
  } else {
    insertSql = `INSERT INTO order_items (
        tenant_id, id, order_id, sku, quantity, unit_price_cents,
        mtds_lastupdated_ts, mtds_deleted_at
      ) VALUES (
        $1, $2::uuid, '00000000-0000-0000-0000-000000000000', '', 0, 0, $3, $3
      ) RETURNING *`;
    params = [tenantId, id, serverVersion];
  }

  const inserted = await client.query(insertSql, params);
  return stripMeta(inserted.rows[0] as Record<string, unknown>);
}

export type ApplyOneResult =
  | { kind: 'ack'; ack: MutationAckMessage; streamOp?: StreamOperation }
  | { kind: 'duplicate'; ack: MutationAckMessage }
  | { kind: 'in_progress'; ack: MutationAckMessage };

/**
 * Apply a single mutation inside an open PostgreSQL transaction.
 * When [deferCommitLog] is true, successful ops are returned as streamOps
 * for the caller to coalesce into one appendCommit.
 */
export async function applyOneMutationInTxn(
  client: PgClient,
  tenantId: string,
  message: MutationMessage,
  _options: { deferStreamCommit: boolean },
): Promise<ApplyOneResult> {
  const claim = await claimOrLoadMutation(
    client,
    tenantId,
    message.replicaId,
    message.mutationSeq,
  );

  if (claim.kind === 'duplicate') {
    metrics.duplicateMutations += 1;
    return { kind: 'duplicate', ack: claim.ack };
  }
  if (claim.kind === 'in_progress') {
    return {
      kind: 'in_progress',
      ack: {
        type: 'mutation_ack',
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'rejected',
        code: 'in_progress',
        message: 'Mutation claim unavailable; retry',
      },
    };
  }

  let table: AllowedTable;
  try {
    table = schemaRegistry.assertCompatible(message.table, message.schemaHash);
  } catch (err) {
    metrics.schemaMismatches += 1;
    const code = err instanceof SchemaError ? err.code : 'schema_error';
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: message.replicaId,
      mutationSeq: message.mutationSeq,
      status: 'rejected',
      code,
      message: err instanceof Error ? err.message : 'schema error',
    };
    await completeMutation(
      client,
      tenantId,
      message.replicaId,
      message.mutationSeq,
      ack,
    );
    return { kind: 'ack', ack };
  }

  const id = requireUuidKey(message.key);
  const current = await loadRow(client, table, tenantId, id);

  // Row-level remove-wins still gates resurrection for legacy full-row upserts.
  // Explicit `restore` bypasses that gate and bumps lifecycle generation.
  const rowOpForGate =
    message.operation === 'restore' ? 'upsert' : message.operation;
  const decision =
    message.operation === 'restore'
      ? ({ action: 'apply', reason: 'explicit_restore' } as const)
      : lwwRemoveWins.decide(
          current
            ? {
                version: current.version,
                deleted: current.deleted,
                data: current.data,
              }
            : null,
          {
            operation: rowOpForGate,
            baseVersion: message.baseVersion,
            payload: message.payload ?? null,
          },
        );

  if (decision.action === 'reject') {
    metrics.deleteUpdateConflicts += 1;
    const ack: MutationAckMessage = {
      type: 'mutation_ack',
      replicaId: message.replicaId,
      mutationSeq: message.mutationSeq,
      status: 'conflict',
      code: decision.code,
      message: decision.reason,
      serverVersion: current?.version,
      row: current ? stripMeta(current.data) : null,
    };
    await completeMutation(
      client,
      tenantId,
      message.replicaId,
      message.mutationSeq,
      ack,
    );
    return { kind: 'ack', ack };
  }

  const clientHlc = tryParseClientHlc(message);
  let maxSkewNs = String(5n * 60n * 1_000_000_000n);
  try {
    maxSkewNs = loadEnv().MTDS_HLC_MAX_SKEW_NS;
  } catch {
    // Unit harnesses without full env fall back to default skew bound.
  }
  const { serverHlc, skewCapped } = await stampServerHlc(
    client,
    tenantId,
    clientHlc,
    maxSkewNs,
  );

  const versionResult = await client.query<{ v: string }>(
    `SELECT nextval('mtds_change_seq')::text AS v`,
  );
  const serverVersion = Number(versionResult.rows[0]!.v);
  const schemaHash = schemaRegistry.hash(table);

  const existingMeta = await loadRowCrdtMeta(
    client,
    tenantId,
    table,
    message.key,
  );
  let lifecycle = existingMeta
    ? decodeLifecycle(existingMeta.lifecycle)
    : emptyLifecycle();
  let fieldsMeta: Record<string, unknown> = {
    ...(existingMeta?.fields ?? {}),
  };

  let row: Record<string, unknown> | null = null;
  let streamOperation: 'upsert' | 'delete' =
    message.operation === 'delete' ? 'delete' : 'upsert';

  if (message.operation === 'delete') {
    lifecycle = applyLifecycleOp(lifecycle, {
      opId: opIdOf(message),
      kind: 'delete',
      generation: lifecycle.generation,
      hlc: serverHlc,
    });
    row = await applyDelete(client, table, tenantId, id, serverVersion);
  } else if (message.operation === 'restore') {
    lifecycle = applyLifecycleOp(lifecycle, {
      opId: opIdOf(message),
      kind: 'restore',
      generation: lifecycle.generation,
      hlc: serverHlc,
    });
    if (!message.payload || typeof message.payload !== 'object') {
      throw new Error('restore requires payload object');
    }
    const fieldResult = await applyFieldChanges(
      client,
      tenantId,
      table,
      message,
      serverHlc,
      { ...message.payload, id },
    );
    if (fieldResult.rejected) {
      const ack: MutationAckMessage = {
        type: 'mutation_ack',
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'rejected',
        code: fieldResult.rejected.code,
        message: fieldResult.rejected.message,
      };
      await completeMutation(
        client,
        tenantId,
        message.replicaId,
        message.mutationSeq,
        ack,
      );
      return { kind: 'ack', ack };
    }
    fieldsMeta = fieldResult.fieldsMeta;
    row = await applyUpsert(
      client,
      table,
      tenantId,
      id,
      fieldResult.payload,
      serverVersion,
    );
  } else {
    // upsert
    if (!message.payload || typeof message.payload !== 'object') {
      throw new Error('upsert requires payload object');
    }
    lifecycle = applyLifecycleOp(lifecycle, {
      opId: opIdOf(message),
      kind: 'update',
      generation: lifecycle.generation,
      hlc: serverHlc,
    });
    if (lifecycle.deleted || lifecycle.staleRejected) {
      metrics.deleteUpdateConflicts += 1;
      const ack: MutationAckMessage = {
        type: 'mutation_ack',
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'conflict',
        code: 'remove_wins',
        message: 'lifecycle blocks stale update',
        serverVersion: current?.version,
        row: current ? stripMeta(current.data) : null,
      };
      await completeMutation(
        client,
        tenantId,
        message.replicaId,
        message.mutationSeq,
        ack,
      );
      return { kind: 'ack', ack };
    }

    const fieldResult = await applyFieldChanges(
      client,
      tenantId,
      table,
      message,
      serverHlc,
      { ...message.payload, id },
    );
    if (fieldResult.rejected) {
      const ack: MutationAckMessage = {
        type: 'mutation_ack',
        replicaId: message.replicaId,
        mutationSeq: message.mutationSeq,
        status: 'conflict',
        code: fieldResult.rejected.code,
        message: fieldResult.rejected.message,
        serverVersion: current?.version,
        row: current ? stripMeta(current.data) : null,
      };
      await completeMutation(
        client,
        tenantId,
        message.replicaId,
        message.mutationSeq,
        ack,
      );
      return { kind: 'ack', ack };
    }
    fieldsMeta = fieldResult.fieldsMeta;
    row = await applyUpsert(
      client,
      table,
      tenantId,
      id,
      fieldResult.payload,
      serverVersion,
    );
  }

  await upsertRowCrdtMeta(client, {
    tenantId,
    tableName: table,
    primaryKey: message.key,
    fields: fieldsMeta,
    lifecycle: encodeLifecycle(lifecycle),
    policyVersion: POLICY_SEMANTICS_VERSION,
    updatedHlc: serverHlc,
  });

  const causalMeta = {
    hlc: serverHlc,
    clientHlc: clientHlc,
    skewCapped,
    deviceEpoch: message.deviceEpoch ?? 1,
    opId: opIdOf(message),
    causalContext: message.causalContext ?? null,
    policyVersion: POLICY_SEMANTICS_VERSION,
    fields: fieldsMeta,
    lifecycle: encodeLifecycle(lifecycle),
  };

  await insertChangeLog(client, {
    serverVersion,
    tenantId,
    tableName: table,
    rowKey: message.key,
    operation: streamOperation,
    originReplicaId: message.replicaId,
    originMutationSeq: message.mutationSeq,
    payload: row,
    schemaHash,
  });

  const streamOp: StreamOperation = {
    tableName: table,
    operation: streamOperation,
    primaryKey: message.key,
    rowData: row,
    mtdsLastUpdatedTs: serverVersion,
    originReplicaId: message.replicaId,
    originMutationSeq: message.mutationSeq,
    schemaHash,
    causalMeta,
  };

  const ack: MutationAckMessage = {
    type: 'mutation_ack',
    replicaId: message.replicaId,
    mutationSeq: message.mutationSeq,
    status: 'committed',
    serverVersion,
    row,
  };
  await completeMutation(
    client,
    tenantId,
    message.replicaId,
    message.mutationSeq,
    ack,
  );

  metrics.mutationsProcessed += 1;
  return { kind: 'ack', ack, streamOp };
}
