// Created by Cory McCabe
import { assistantPlatform } from './assistant-instructions';
import type { AIAssistant, assistantDestination } from './ai-assistant';
import type { Task } from './model';

type TaskVersion = Pick<Task, 'id' | 'updatedAt'>;

// A workspace refresh may replace the task without changing the open editor's fields.
export function reviewedHandoffTarget(opened: TaskVersion, current: TaskVersion) {
  if (opened.id !== current.id || opened.updatedAt !== current.updatedAt) return null;
  return { id: opened.id, expectedUpdatedAt: opened.updatedAt };
}

// A null result asks the caller to show the chooser for this task version.
export async function readHandoffResponse(
  response: Response,
  assistant: AIAssistant | undefined,
  refresh: () => Promise<void>,
) {
  const result = (await response.json()) as {
    error?: string;
    assistantChoices?: unknown[];
    handoff?: { prompt: string; assistant?: string };
  };
  if (response.ok && !assistant && result.assistantChoices) return null;
  // Another device may have disabled the chooser or changed the task.
  // Refresh before the next click, never retry with a different destination.
  if (response.status === 409) await refresh();
  if (!response.ok || !result.handoff?.prompt || (assistant && result.handoff.assistant !== assistant))
    throw new Error(result.error || 'Could not prepare this task. Try again.');
  return result.handoff;
}

type Destination = ReturnType<typeof assistantDestination>;
export type LaunchTarget = 'app' | 'browser';

// The first copy needs confirmation. A retry already has a chosen destination,
// but the user may have copied something else since the previous attempt.
export async function preparePasteHandoff(
  prompt: string,
  action: 'initial' | LaunchTarget,
  signal: AbortSignal,
  write = (text: string) => navigator.clipboard.writeText(text),
) {
  if (signal.aborted) return null;
  let copied = false;
  try {
    await write(prompt);
    copied = true;
  } catch {
    // The dialog provides the full brief for manual copying.
  }
  if (signal.aborted) return null;
  const target: LaunchTarget = action === 'browser' ? 'browser' : 'app';
  if (action === 'initial' || !copied) return { kind: 'copy', copied, target } as const;
  return { kind: 'open', target } as const;
}

type LaunchEnvironment = {
  platform: ReturnType<typeof assistantPlatform>;
  active: boolean;
  open: (url: string) => void;
};

function assistantUrl(destination: Destination, platform: LaunchEnvironment['platform']) {
  if (platform === 'ios') return destination.mobileAppUrl;
  if (platform === 'macos') {
    // These providers register specific paths for their Mac apps. Their web
    // home pages don't match the Mac entries in apple-app-site-association.
    switch (destination.assistant) {
      case 'gemini': return 'https://gemini.google.com/chat';
      case 'perplexity': return 'https://www.perplexity.ai/search/';
      case 'copilot': return 'https://copilot.microsoft.com/tasks';
    }
  }
  return destination.appUrl ?? destination.browserUrl;
}

// A permission prompt can blur the window even when the user cancels. Keep
// a direct retry and a user-controlled browser fallback for desktop launches.
export function launchAssistant(
  destination: Destination,
  environment: LaunchEnvironment = {
    platform: assistantPlatform(navigator.userAgent, navigator.maxTouchPoints),
    active: navigator.userActivation?.isActive !== false,
    open: (url) => window.location.assign(url),
  },
) {
  const url = assistantUrl(destination, environment.platform);
  if (environment.platform === 'ios' || url === destination.browserUrl) {
    environment.open(url);
    return 'navigated';
  }
  // A slow request or clipboard write can outlive the original click.
  if (!environment.active) return 'ready';
  try {
    environment.open(url);
    return 'attempted';
  } catch {
    return 'blocked';
  }
}
