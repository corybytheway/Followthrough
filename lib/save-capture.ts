// Created by Cory McCabe
import { openAIConnection } from './openai-connection';
import { prepareCaptureDrafts, type CaptureContext } from './capture-pipeline';
import { readWorkspace, mutate } from './store';
import { tokenHash } from './shortcut-capture';
import { InputError } from './validation';
import type { Project, Task } from './model';
import { emailCaptureTasks } from './email-task-reconciliation';

export async function saveNaturalLanguageCapture(
  ownerId: string,
  source: string,
  captureGroupId: string,
  context?: CaptureContext,
) {
  const email = Boolean(context?.email);
  const inGroup = (tasks: Task[]) =>
    email ? emailCaptureTasks(tasks, captureGroupId) : tasks
      .filter(
        (task) =>
          task.captureGroupId === captureGroupId || task.id === captureGroupId,
      )
      .sort((a, b) => (a.captureIndex || 0) - (b.captureIndex || 0));
  const result = (tasks: Task[], duplicate: boolean, projects: Project[]) => ({
    tasks,
    duplicate,
    projects,
    updatedTaskIds: tasks
      .filter((task) => task.emailUpdates?.some((update) => update.captureGroupId === captureGroupId))
      .map((task) => task.id),
  });
  let captures: { captureId: string; task: Record<string, unknown> }[] | undefined;
  for (let attempt = 0; attempt < 4; attempt++) {
    const current = await readWorkspace(ownerId);
    const existing = inGroup(current.workspace.tasks);
    if (existing.length) return result(existing, true, current.workspace.projects);
    if (!captures || email) {
      const config = await openAIConnection(ownerId);
      const drafts = await prepareCaptureDrafts(
        source, current.workspace, config.key, config.model, ownerId, context, captureGroupId,
      );
      captures = await Promise.all(
        drafts.map(async (task, index) => ({
          captureId: index === 0 ? captureGroupId
            : 'capture_' + (await tokenHash(`${captureGroupId}:task:${String(index)}`)),
          task: { ...task, source },
        })),
      );
    }
    try {
      const saved = await mutate(ownerId, {
        action: email ? 'capture_email_tasks' : 'capture_tasks',
        captureGroupId,
        captures,
        requestId: captureGroupId,
        ...(email ? { revision: current.revision } : {}),
      });
      const tasks = (saved.result.tasks as Task[] | undefined) || inGroup(saved.state.tasks);
      if (!tasks.length) throw new Error('Capture result missing.');
      return result(tasks, saved.result.duplicate === true, saved.state.projects);
    } catch (error) {
      if (!(error instanceof InputError) || error.status !== 409 || attempt === 3) throw error;
      // Re-read and reinterpret email against the latest scope/progress. The
      // next attempt also checks for a concurrently saved receipt first.
    }
  }
  throw new Error('Capture result missing.');
}
