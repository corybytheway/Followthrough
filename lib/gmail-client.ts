// Created by Cory McCabe
// Shape of legacy suggestion state during removal of inbox review.
export type GmailCheckpoint = {
  replays?: Record<string, { id: string; expiresAt: number }>;
  analysisVersion?: number;
  historyId?: string;
  scanHistoryId?: string;
  scanPageToken?: string;
  historyPageToken?: string;
  queue: string[];
};
