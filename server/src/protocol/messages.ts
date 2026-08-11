export type ClientMessageType =
  | 'hello'
  | 'auth_refresh'
  | 'mutation'
  | 'sync_request'
  | 'snapshot_request'
  | 'ping';

export type ServerMessageType =
  | 'hello_ack'
  | 'mutation_ack'
  | 'table_advanced'
  | 'change'
  | 'change_batch'
  | 'sync_complete'
  | 'snapshot_begin'
  | 'snapshot_batch'
  | 'snapshot_end'
  | 'error'
  | 'pong';

export type MessageType = ClientMessageType | ServerMessageType;

export type RowKey = Record<string, string | number | boolean>;

export interface HelloMessage {
  type: 'hello';
  protocolVersion: number;
  replicaId: string;
  tid?: string;
  discoveryEpoch?: number;
  clientSdkVersion?: string;
}

export interface HelloAckMessage {
  type: 'hello_ack';
  protocolVersion: number;
  serverId: string;
  tid: string;
  schemaHashes: Record<string, string>;
  capabilities: {
    syncBatchSize: number;
    snapshotBatchSize: number;
    maxMessageBytes: number;
  };
}

export interface AuthRefreshMessage {
  type: 'auth_refresh';
  token: string;
}

export interface MutationMessage {
  type: 'mutation';
  replicaId: string;
  mutationSeq: number;
  table: string;
  operation: 'upsert' | 'delete';
  key: RowKey;
  baseVersion: number;
  payload?: Record<string, unknown> | null;
  schemaHash?: string;
}

export interface MutationAckMessage {
  type: 'mutation_ack';
  replicaId: string;
  mutationSeq: number;
  status: 'committed' | 'duplicate' | 'rejected' | 'conflict';
  serverVersion?: number;
  row?: Record<string, unknown> | null;
  code?: string;
  message?: string;
}

export interface TableAdvancedMessage {
  type: 'table_advanced';
  table: string;
  throughVersion: number;
}

export interface SyncRequestMessage {
  type: 'sync_request';
  table: string;
  cursor: number;
  schemaHash?: string;
}

export interface ChangeMessage {
  type: 'change';
  table: string;
  operation: 'upsert' | 'delete';
  key: RowKey;
  serverVersion: number;
  originReplicaId?: string | null;
  originMutationSeq?: number | null;
  row?: Record<string, unknown> | null;
  schemaHash?: string;
}

export interface ChangeBatchMessage {
  type: 'change_batch';
  table: string;
  changes: ChangeMessage[];
}

export interface SyncCompleteMessage {
  type: 'sync_complete';
  table: string;
  cursor: number;
}

export interface SnapshotRequestMessage {
  type: 'snapshot_request';
  table: string;
  schemaHash?: string;
}

export interface SnapshotBeginMessage {
  type: 'snapshot_begin';
  table: string;
  cursor: number;
}

export interface SnapshotBatchMessage {
  type: 'snapshot_batch';
  table: string;
  rows: Array<Record<string, unknown>>;
}

export interface SnapshotEndMessage {
  type: 'snapshot_end';
  table: string;
  cursor: number;
}

export interface ErrorMessage {
  type: 'error';
  code: string;
  message: string;
  fatal?: boolean;
}

export interface PingMessage {
  type: 'ping';
  nonce?: string;
}

export interface PongMessage {
  type: 'pong';
  nonce?: string;
}

export type ClientMessage =
  | HelloMessage
  | AuthRefreshMessage
  | MutationMessage
  | SyncRequestMessage
  | SnapshotRequestMessage
  | PingMessage;

export type ServerMessage =
  | HelloAckMessage
  | MutationAckMessage
  | TableAdvancedMessage
  | ChangeMessage
  | ChangeBatchMessage
  | SyncCompleteMessage
  | SnapshotBeginMessage
  | SnapshotBatchMessage
  | SnapshotEndMessage
  | ErrorMessage
  | PongMessage;

export type ProtocolMessage = ClientMessage | ServerMessage;

export const PROTOCOL_VERSION = 1;
