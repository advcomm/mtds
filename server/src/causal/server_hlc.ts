import type { PgClient } from '../postgres/pool.js';
import {
  mergeServerHlc,
  nowWallNs,
  parseHlc,
  zeroHlc,
  type Hlc,
} from '../causal/hlc.js';
import { metrics } from '../observability/metrics.js';

/**
 * Durable per-tenant server HLC for authoritative causal stamps.
 */
export async function loadServerHlc(
  client: PgClient,
  tenantId: string,
): Promise<Hlc> {
  const result = await client.query<{
    physical_ns: string;
    logical: number;
  }>(
    `SELECT physical_ns::text AS physical_ns, logical
     FROM mtds_server_hlc
     WHERE tenant_id = $1`,
    [tenantId],
  );
  const row = result.rows[0];
  if (!row) return zeroHlc();
  return parseHlc({ physicalNs: row.physical_ns, logical: Number(row.logical) });
}

export async function storeServerHlc(
  client: PgClient,
  tenantId: string,
  hlc: Hlc,
): Promise<void> {
  await client.query(
    `INSERT INTO mtds_server_hlc (tenant_id, physical_ns, logical, updated_at)
     VALUES ($1, $2::numeric, $3, now())
     ON CONFLICT (tenant_id) DO UPDATE SET
       physical_ns = EXCLUDED.physical_ns,
       logical = EXCLUDED.logical,
       updated_at = now()`,
    [tenantId, hlc.physicalNs, hlc.logical],
  );
}

export async function stampServerHlc(
  client: PgClient,
  tenantId: string,
  clientHlc: Hlc | null | undefined,
  maxSkewNs: string,
): Promise<{ serverHlc: Hlc; skewCapped: boolean }> {
  const current = await loadServerHlc(client, tenantId);
  const wall = nowWallNs();
  const merged = mergeServerHlc(
    current,
    clientHlc ?? zeroHlc(),
    wall,
    maxSkewNs,
  );
  if (merged.skewCapped) {
    metrics.hlcSkewEvents += 1;
  }
  await storeServerHlc(client, tenantId, merged.hlc);
  return { serverHlc: merged.hlc, skewCapped: merged.skewCapped };
}
