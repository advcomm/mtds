import { writeJson } from '../../http/errors.js';
import {
  ALLOWED_TABLES,
  schemaRegistry,
  type AllowedTable,
} from '../../schema/registry.js';
import type { AuthedHandler } from '../context.js';

/** GET /mtds/v2/schema */
export const handleSchema: AuthedHandler = async (ctx, auth, _req, res) => {
  const hashes = schemaRegistry.allHashes();
  const tables = ALLOWED_TABLES.map((name: AllowedTable) => {
    const def = schemaRegistry.get(name);
    return {
      tableName: def.tableName,
      primaryKey: def.primaryKey,
      columns: def.columns,
      conflictPolicy: def.conflictPolicy,
      schemaHash: hashes[name],
    };
  });

  writeJson(res, 200, {
    protocolVersion: 2,
    serverId: ctx.env.MTDS_SERVER_ID,
    tid: auth.tid,
    schemaHashes: hashes,
    tables,
  });
};
