// Created by Cory McCabe
import { assistantPlatform } from './assistant-instructions';
import type { AIAssistant } from './ai-assistant';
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

type Destination = { appUrl: string | null; browserUrl: string; mobileAppUrl?: string };
type LaunchEnvironment = {
  open: (url: string) => void;
  listen: (event: 'blur' | 'hidden', callback: () => void) => () => void;
  schedule: (callback: () => void, milliseconds: number) => () => void;
};

/** Protocol launches have no browser installation API. Stop fallback on focus loss. */
export function launchAssistant(
  destination: Destination,
  environment: LaunchEnvironment,
) {
  let finished = false;
  const cleanups: (() => void)[] = [];
  const stop = () => {
    finished = true;
    for (const cleanup of cleanups) cleanup();
  };
  const fallback = () => {
    if (finished) return;
    stop();
    environment.open(destination.browserUrl);
  };
  if (destination.appUrl?.startsWith('https://')) {
    // Universal links let the OS route directly to the installed app or web.
    stop();
    environment.open(destination.appUrl);
    return stop;
  }
  if (!destination.appUrl) {
    fallback();
    return stop;
  }
  cleanups.push(
    environment.listen('blur', stop),
    environment.listen('hidden', stop),
  );
  cleanups.push(environment.schedule(fallback, 1800));
  try {
    environment.open(destination.appUrl);
  } catch {
    fallback();
  }
  return stop;
}

export function launchAssistantInBrowser(destination: Destination) {
  const mobile = assistantPlatform(navigator.userAgent, navigator.maxTouchPoints) === 'ios';
  // Provider-owned universal links route to the app, with OS browser fallback.
  if (mobile && destination.mobileAppUrl) {
    window.location.assign(destination.mobileAppUrl);
    return () => {};
  }
  return launchAssistant(destination, {
    open: (url) => window.location.assign(url),
    listen: (event, callback) => {
      const handler = () => {
        if (event === 'blur' || document.hidden) callback();
      };
      const target = event === 'blur' ? window : document;
      const name = event === 'blur' ? 'blur' : 'visibilitychange';
      target.addEventListener(name, handler);
      return () => target.removeEventListener(name, handler);
    },
    schedule: (callback, milliseconds) => {
      const timer = window.setTimeout(callback, milliseconds);
      return () => window.clearTimeout(timer);
    },
  });
}
