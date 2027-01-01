// Created by Cory McCabe
import {
  allowsTaskSplitting,
  savedSplitPreference,
  type SplitPreference,
} from './task-duration';

export function projectShortName(
  project: Pick<Project, 'name' | 'shortName'>,
): string {
  // Saved projects without a separate label keep their existing task prefix.
  return project.shortName?.trim() || project.name;
}
export function suggestProjectShortName(name: string): string {
  const words = name.trim().match(/[\p{L}\p{N}]+|&/gu) || [];
  if (words.length < 2) return name.trim();
  return words
    .map((word) =>
      /^(and|&)$/i.test(word) ? '&' : Array.from(word)[0].toUpperCase(),
    )
    .join('');
}
export function taskLabel(
  title: string,
  project?: Pick<Project, 'name' | 'shortName' | 'aliases'> | string,
  // Project task views already provide the context; stored titles stay intact.
  showProjectPrefix = true,
): string {
  const shortName =
    typeof project === 'string'
      ? project
      : project && projectShortName(project);
  const labels =
    typeof project === 'string'
      ? [project]
      : project
        ? [shortName!, project.name, ...project.aliases]
        : ['Task'];
  // Accept older calendar titles and runners copied without the emoji selector.
  let name = title
    .replace(/^(?:\s*(?:⚡|🏃\u200D➡)[\uFE0E\uFE0F]?\s*)+/u, '')
    .trimStart();
  // Titles from older imports may already contain the full name or an alias.
  let prefix: string | undefined;
  while (
    (prefix = labels.find((label) =>
      name.toLowerCase().startsWith(label.toLowerCase() + ': '),
    ))
  )
    name = name.slice(prefix.length + 2);
  return showProjectPrefix && shortName ? shortName + ': ' + name : name;
}
export type Step = { id: string; title: string; done: boolean };
export type Project = {
  id: string;
  name: string;
  shortName?: string;
  aliases: string[];
  description: string;
  color: string;
};
export type Task = {
  behavior?: {
    deferredAt?: string[];
    lastProgressAt?: string;
    readySince?: string;
  };
  provenance?: { suggestionId: string; kind: string; url?: string };
  deletedAt?: string;
  statusBeforeDelete?: Task['status'];
  captureMode?: 'basic' | 'ai';
  captureGroupId?: string;
  captureIndex?: number;
  emailUpdates?: { captureGroupId: string; captureIndex: number; source: string }[];
  id: string;
  title: string;
  projectId: string | null;
  notes: string;
  source: string;
  steps: Step[];
  estimateMinutes: number;
  estimateProvisional?: boolean;
  remainingMinutes: number;
  /** Cumulative minutes explicitly logged. Older duration differences are not logs. */
  loggedMinutes?: number;
  priority: 'top' | 'high' | 'medium' | 'low';
  status: 'ready' | 'waiting' | 'done' | 'archived';
  dueDate: string | null;
  notBefore: string | null;
  blockers: string[];
  splittable: boolean;
  splitPreference?: SplitPreference;
  createdAt: string;
  updatedAt: string;
  completedAt: string | null;
};
export function normalizeTaskSplitting(task: Task): Task {
  const splitPreference = savedSplitPreference(task);
  const splittable = allowsTaskSplitting(task.estimateMinutes, splitPreference);
  return { ...task, splitPreference, splittable };
}

export type BusyEvent = {
  id: string;
  title: string;
  start: string;
  end: string;
  source: 'manual' | 'google' | 'icloud' | 'zoho';
  accountId?: string;
};
export type Block = {
  id: string;
  taskId: string;
  start: string;
  end: string;
  kind: 'task';
};
export type Settings = {
  aiAssistant?: import('./ai-assistant').AIAssistant;
  askForAssistant?: boolean;
  timeZone: string;
  workStart: string;
  workEnd: string;
  workDays: number[];
  maxBlockMinutes: number;
  /** Legacy storage field; break timing follows maxBlockMinutes. */
  breakEveryMinutes: number;
  breakMinutes: number;
};
export type Workspace = {
  version: 1;
  projects: Project[];
  tasks: Task[];
  busy: BusyEvent[];
  blocks: Block[];
  settings: Settings;
  plannedAt: string | null;
  recentRequests: string[];
  // Server-only receipt committed atomically with the first captured task.
  firstTrialCaptureAt?: string;
  firstSandboxCaptureAt?: string;
};
export type PlanWarning = {
  taskId: string;
  reason: 'blocked' | 'waiting' | 'capacity' | 'deadline';
  message: string;
  splitActionLabel?: string;
};

// Both dates are calendar days in the workspace's time zone.
export function taskDeadlineAlert(
  task: Pick<Task, 'dueDate' | 'status' | 'deletedAt'>,
  currentDate: string,
  atRisk: boolean,
): 'overdue' | 'at-risk' | null {
  if (
    !task.dueDate ||
    task.deletedAt ||
    task.status === 'done' ||
    task.status === 'archived'
  )
    return null;
  if (task.dueDate < currentDate) return 'overdue';
  return atRisk ? 'at-risk' : null;
}

export type Snapshot = Workspace & {
  // Missing during rollout, null when the service cannot resolve this owner.
  membership?: import('./membership').Membership | null;
  currentDate: string;
  revision: number;
  warnings: PlanWarning[];
  integrations: {
    ai: boolean;
    google: boolean;
    icloud: boolean;
    zoho: boolean;
    calendarSyncEnabled: boolean;
    background: boolean;
    email: {
      connected: boolean;
      address: string;
      allowedSenders: string[];
    };
    emailSetupAvailable: boolean;
    basecampAvailable?: boolean;
  };
};
export const COLORS = [
  '#4266d5',
  '#8660bf',
  '#168882',
  '#c37037',
  '#b34d7c',
  '#5b7292',
];
export function initialWorkspace(): Workspace {
  const projects = [
    ['Orbit', 'orbit', 'Invoicing, time tracking, and running your business.'],
    [
      'Meta Note',
      'metanote,meta-note,meta note',
      'Notes and markers for post-production workflows.',
    ],
    [
      'Recording Station',
      'recording station',
      'Recording, cameras, audio, and studio operations.',
    ],
    [
      'HP Studios',
      'hp studio,hp studios',
      'Studio services, bookings, and client work.',
    ],
    [
      'CoryMcCabe.com',
      'corymccabe.com,cory mccabe website,personal website',
      'Your personal website and portfolio.',
    ],
    [
      'Triplegliss Studio',
      'triplegliss,triplegliss studio',
      'Studio apps and work that spans products.',
    ],
  ].map(([name, aliases, description], i) => ({
    id: `project-${i + 1}`,
    name,
    aliases: aliases.split(','),
    description,
    color: COLORS[i],
  }));
  return {
    version: 1,
    projects,
    tasks: [],
    busy: [],
    blocks: [],
    plannedAt: null,
    recentRequests: [],
    settings: {
      timeZone: 'America/Chicago',
      workStart: '09:00',
      workEnd: '19:30',
      workDays: [0, 1, 2, 3, 4, 5, 6],
      maxBlockMinutes: 90,
      breakEveryMinutes: 90,
      breakMinutes: 30,
    },
  };
}

// New accounts start with their own empty plan. Existing saved workspaces,
// including the original owner's projects and settings, are never rewritten.
export function newAccountWorkspace(): Workspace {
  return {
    version: 1,
    projects: [],
    tasks: [],
    busy: [],
    blocks: [],
    plannedAt: null,
    recentRequests: [],
    settings: {
      timeZone: 'UTC',
      workStart: '09:00',
      workEnd: '17:00',
      workDays: [1, 2, 3, 4, 5],
      maxBlockMinutes: 90,
      breakEveryMinutes: 90,
      breakMinutes: 30,
    },
  };
}
export {
  WORKDAY_MINUTES,
  WORKWEEK_MINUTES,
  MAX_TASK_MINUTES,
  TASK_DURATION_PRESETS,
  taskDurationPreset,
  taskDurationOptions,
  taskEditorDurations,
  addedTaskTime,
  minutesLabel,
} from './task-duration';
