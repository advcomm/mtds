import type { FieldPolicyName } from './policies.js';
import {
  POLICY_SEMANTICS_VERSION,
  PolicyVersionMismatchError,
} from './policies.js';

export interface FieldPolicyConfig {
  table: string;
  field: string; // column or JSON path like profile.preferences.tags
  policy: FieldPolicyName;
  /** Optional state-machine name / config key */
  config?: Record<string, unknown>;
}

export interface TableFieldPolicyMap {
  table: string;
  policyVersion: number;
  /** field → policy; missing fields default to lww_register */
  fields: Record<string, FieldPolicyConfig>;
  /** Row-level lifecycle policy (default remove_wins_lifecycle) */
  rowLifecycle: FieldPolicyName;
}

/**
 * Declarative field policy registry.
 * Extends existing table schema registration rather than a disconnected system.
 */
export class FieldPolicyRegistry {
  private readonly tables = new Map<string, TableFieldPolicyMap>();

  registerTable(def: TableFieldPolicyMap): void {
    this.tables.set(def.table, def);
  }

  getTable(table: string): TableFieldPolicyMap {
    const existing = this.tables.get(table);
    if (existing) return existing;
    return {
      table,
      policyVersion: POLICY_SEMANTICS_VERSION,
      fields: {},
      rowLifecycle: 'remove_wins_lifecycle',
    };
  }

  policyFor(table: string, field: string): FieldPolicyName {
    const t = this.getTable(table);
    return t.fields[field]?.policy ?? 'lww_register';
  }

  policyVersion(table: string): number {
    return this.getTable(table).policyVersion;
  }

  assertClientPolicyVersion(table: string, clientVersion: number | undefined): void {
    if (clientVersion == null) return;
    const server = this.policyVersion(table);
    if (clientVersion !== server) {
      throw new PolicyVersionMismatchError(clientVersion, server);
    }
  }
}

/** Default demo registry matching expanded customers policies from the prompt. */
export function buildDefaultFieldPolicyRegistry(): FieldPolicyRegistry {
  const reg = new FieldPolicyRegistry();

  const customersFields: Record<string, FieldPolicyConfig> = {
    name: {
      table: 'customers',
      field: 'name',
      policy: 'lww_register',
    },
    email: {
      table: 'customers',
      field: 'email',
      policy: 'server_arbitrated',
    },
    display_name: {
      table: 'customers',
      field: 'display_name',
      policy: 'mv_register',
    },
    login_count: {
      table: 'customers',
      field: 'login_count',
      policy: 'g_counter',
    },
    credit_delta: {
      table: 'customers',
      field: 'credit_delta',
      policy: 'pn_counter',
    },
    tags: {
      table: 'customers',
      field: 'tags',
      policy: 'add_wins_or_set',
    },
    blocked_users: {
      table: 'customers',
      field: 'blocked_users',
      policy: 'remove_wins_set',
    },
    profile_json: {
      table: 'customers',
      field: 'profile_json',
      policy: 'map_crdt',
    },
    username: {
      table: 'customers',
      field: 'username',
      policy: 'server_arbitrated',
    },
  };

  reg.registerTable({
    table: 'customers',
    policyVersion: POLICY_SEMANTICS_VERSION,
    fields: customersFields,
    rowLifecycle: 'remove_wins_lifecycle',
  });

  reg.registerTable({
    table: 'orders',
    policyVersion: POLICY_SEMANTICS_VERSION,
    fields: {
      status: {
        table: 'orders',
        field: 'status',
        policy: 'server_state_machine',
        config: { machine: 'payment' },
      },
      total_cents: {
        table: 'orders',
        field: 'total_cents',
        policy: 'lww_register',
      },
      customer_id: {
        table: 'orders',
        field: 'customer_id',
        policy: 'lww_register',
      },
    },
    rowLifecycle: 'remove_wins_lifecycle',
  });

  reg.registerTable({
    table: 'order_items',
    policyVersion: POLICY_SEMANTICS_VERSION,
    fields: {
      quantity: {
        table: 'order_items',
        field: 'quantity',
        policy: 'pn_counter',
      },
      sku: {
        table: 'order_items',
        field: 'sku',
        policy: 'lww_register',
      },
      unit_price_cents: {
        table: 'order_items',
        field: 'unit_price_cents',
        policy: 'lww_register',
      },
      order_id: {
        table: 'order_items',
        field: 'order_id',
        policy: 'lww_register',
      },
    },
    rowLifecycle: 'remove_wins_lifecycle',
  });

  return reg;
}

export const fieldPolicyRegistry = buildDefaultFieldPolicyRegistry();
