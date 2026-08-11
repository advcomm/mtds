import { createHash } from 'node:crypto';

export type ConflictPolicyName = 'lww_remove_wins';

export interface TableSchemaDef {
  tableName: string;
  primaryKey: string[];
  columns: Array<{
    name: string;
    type: string;
    nullable: boolean;
  }>;
  conflictPolicy: ConflictPolicyName;
}

export const ALLOWED_TABLES = ['customers', 'orders', 'order_items'] as const;
export type AllowedTable = (typeof ALLOWED_TABLES)[number];

const TABLE_DEFS: Record<AllowedTable, TableSchemaDef> = {
  customers: {
    tableName: 'customers',
    primaryKey: ['id'],
    columns: [
      { name: 'id', type: 'uuid', nullable: false },
      { name: 'name', type: 'text', nullable: false },
      { name: 'email', type: 'text', nullable: true },
      { name: 'mtds_lastupdated_ts', type: 'bigint', nullable: false },
      { name: 'mtds_deleted_at', type: 'bigint', nullable: true },
    ],
    conflictPolicy: 'lww_remove_wins',
  },
  orders: {
    tableName: 'orders',
    primaryKey: ['id'],
    columns: [
      { name: 'id', type: 'uuid', nullable: false },
      { name: 'customer_id', type: 'uuid', nullable: false },
      { name: 'status', type: 'text', nullable: false },
      { name: 'total_cents', type: 'bigint', nullable: false },
      { name: 'mtds_lastupdated_ts', type: 'bigint', nullable: false },
      { name: 'mtds_deleted_at', type: 'bigint', nullable: true },
    ],
    conflictPolicy: 'lww_remove_wins',
  },
  order_items: {
    tableName: 'order_items',
    primaryKey: ['id'],
    columns: [
      { name: 'id', type: 'uuid', nullable: false },
      { name: 'order_id', type: 'uuid', nullable: false },
      { name: 'sku', type: 'text', nullable: false },
      { name: 'quantity', type: 'integer', nullable: false },
      { name: 'unit_price_cents', type: 'bigint', nullable: false },
      { name: 'mtds_lastupdated_ts', type: 'bigint', nullable: false },
      { name: 'mtds_deleted_at', type: 'bigint', nullable: true },
    ],
    conflictPolicy: 'lww_remove_wins',
  },
};

export function computeSchemaHash(def: TableSchemaDef): string {
  const canonical = JSON.stringify({
    tableName: def.tableName,
    primaryKey: def.primaryKey,
    columns: def.columns,
    conflictPolicy: def.conflictPolicy,
  });
  return createHash('sha256').update(canonical).digest('hex');
}

export class SchemaRegistry {
  private readonly hashes = new Map<string, string>();

  constructor() {
    for (const name of ALLOWED_TABLES) {
      this.hashes.set(name, computeSchemaHash(TABLE_DEFS[name]));
    }
  }

  isAllowed(table: string): table is AllowedTable {
    return (ALLOWED_TABLES as readonly string[]).includes(table);
  }

  get(table: AllowedTable): TableSchemaDef {
    return TABLE_DEFS[table];
  }

  hash(table: AllowedTable): string {
    return this.hashes.get(table)!;
  }

  assertCompatible(table: string, schemaHash: string | undefined): AllowedTable {
    if (!this.isAllowed(table)) {
      throw new SchemaError(`Table not allowlisted: ${table}`, 'table_not_allowed');
    }
    if (schemaHash && schemaHash !== this.hash(table)) {
      throw new SchemaError(
        `Schema mismatch for ${table}`,
        'schema_mismatch',
      );
    }
    return table;
  }

  allHashes(): Record<string, string> {
    return Object.fromEntries(this.hashes.entries());
  }
}

export class SchemaError extends Error {
  constructor(
    message: string,
    readonly code: string,
  ) {
    super(message);
    this.name = 'SchemaError';
  }
}

export const schemaRegistry = new SchemaRegistry();
