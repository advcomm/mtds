export interface MetricsSnapshot {
  activeWebSockets: number;
  connectedReplicas: number;
  mutationsProcessed: number;
  duplicateMutations: number;
  notificationsEmitted: number;
  syncBatches: number;
  authFailures: number;
  schemaMismatches: number;
}

export class Metrics {
  activeWebSockets = 0;
  connectedReplicas = 0;
  mutationsProcessed = 0;
  duplicateMutations = 0;
  notificationsEmitted = 0;
  syncBatches = 0;
  authFailures = 0;
  schemaMismatches = 0;

  snapshot(): MetricsSnapshot {
    return {
      activeWebSockets: this.activeWebSockets,
      connectedReplicas: this.connectedReplicas,
      mutationsProcessed: this.mutationsProcessed,
      duplicateMutations: this.duplicateMutations,
      notificationsEmitted: this.notificationsEmitted,
      syncBatches: this.syncBatches,
      authFailures: this.authFailures,
      schemaMismatches: this.schemaMismatches,
    };
  }
}

export const metrics = new Metrics();
