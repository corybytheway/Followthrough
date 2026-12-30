// Created by Cory McCabe
import type { AIRequestUsage } from './ai-usage';
import type { Workspace } from './model';
import { aiDrafts, basicDraft, normalizeGeneratedTitle } from './capture';
import { authoredEmailText } from './email-task-reconciliation';
import {
  emailProjectAssignments,
  type EmailProjectContext,
} from './email-project-matching';
import { taskInput } from './validation';

export type CaptureContext = { email?: EmailProjectContext };

export type PreparedCapture = {
  existingTaskId?: string | null;
  title: string;
  projectId: string | null;
  steps: string[];
  estimateMinutes: number;
  estimateProvisional?: boolean;
  status: 'ready';
  priority: 'top' | 'high' | 'medium' | 'low';
  dueDate: string | null;
  notBefore: string | null;
  notes: string;
  source: string;
  rationale: string;
  blockedByTaskIndexes: number[];
  captureMode: 'basic' | 'ai';
  mode: string;
};

export function fallbackCapture(
  source: string,
  workspace: Workspace,
  factsSource = source,
): PreparedCapture {
  return {
    ...basicDraft(source, workspace, factsSource),
    blockedByTaskIndexes: [],
    status: 'ready',
  };
}

function assignEmailProjects(
  drafts: PreparedCapture[],
  workspace: Workspace,
  context?: CaptureContext,
): PreparedCapture[] {
  if (!context?.email) return drafts;
  const assignments = emailProjectAssignments(
    drafts,
    workspace.projects,
    context.email,
  );
  return drafts.map((draft, index) => {
    const projectId = assignments[index];
    if (projectId === draft.projectId) return draft;
    const project = workspace.projects.find(
      (candidate) => candidate.id === projectId,
    );
    return {
      ...draft,
      projectId,
      title:
        draft.captureMode === 'basic'
          ? project
            ? `Review captured request for ${project.name}`
            : 'Review captured request'
          : normalizeGeneratedTitle(draft.title, project),
    };
  });
}

/**
 * The single interpretation path for every natural-language capture surface.
 * Interfaces may review or immediately save these drafts, but they must not
 * implement their own task-splitting or planning rules.
 */
export async function prepareCaptureDrafts(
  source: string,
  workspace: Workspace,
  key?: string,
  model = 'gpt-5.6-luna',
  ownerId?: string,
  context?: CaptureContext,
  captureKey?: string,
): Promise<PreparedCapture[]> {
  const emailText = context?.email ? authoredEmailText(context.email) : undefined;
  if (key) {
    try {
      const meter =
        ownerId && !context?.email
          ? await (await import('./membership-policy')).captureMeter(
              ownerId,
              workspace,
              captureKey,
            )
          : undefined;
      if (meter?.kind === 'exhausted')
        return [fallbackCapture(source, workspace)];
      const usage: AIRequestUsage | undefined = ownerId
        ? {
            owner: ownerId,
            kind: meter?.kind === 'pro' ? 'pro-capture' : 'standard',
          }
        : undefined;
      const drafts = assignEmailProjects(
        (await aiDrafts(source, workspace, key, model, usage, emailText)).map(
          (draft) => ({ ...draft, source, status: 'ready' as const }),
        ),
        workspace,
        context,
      );
      drafts.forEach((draft) => {
        taskInput(draft, workspace);
        if (draft.existingTaskId && !workspace.tasks.some((task) => task.id === draft.existingTaskId && task.projectId === draft.projectId))
          throw new Error('The email project does not match the existing task.');
      });
      // A multi-task result costs one AI capture. Fallbacks and provider
      // failures spend nothing. A concurrent last use still saves basic text.
      if (meter?.kind === 'free' && !(await meter.consume()))
        return [fallbackCapture(source, workspace)];
      return drafts;
    } catch (error) {
      // Email webhooks can retry. Failed reconciliation must not create a
      // fallback task for work that may already exist.
      if (context?.email) throw error;
      // A model outage must not lose the request or masquerade as AI planning.
    }
  }
  return assignEmailProjects(
    [fallbackCapture(source, workspace, emailText)],
    workspace,
    context,
  );
}
