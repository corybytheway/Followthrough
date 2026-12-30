// Created by Cory McCabe
import { ACTIONS_ORIGIN } from './app-origin';
import { actionHandle } from './calendar-action-owner';
import { calendarActionToken } from './calendar-action-token';
import { calendarConfig } from './calendar-store';
import { assertTaskCanBeHandedOff, codexHandoff } from './codex-handoff';
import type { Settings, Task, Workspace } from './model';
import { AI_ASSISTANTS, aiAssistant, type AIAssistant } from './ai-assistant';
import { InputError } from './validation';

// Resolve after checking ownership and task version. Never issue a brief or
// completion link until the destination is known, even for a stale client.
export function resolveHandoffAssistant(
  task: Task,
  settings: Settings,
  choice: unknown,
): AIAssistant | Response {
  assertTaskCanBeHandedOff(task);
  if (choice !== undefined) {
    const selected = AI_ASSISTANTS.find(({ id }) => id === choice);
    if (!selected) throw new InputError('Choose a supported AI assistant.');
    if (!settings.askForAssistant)
      throw Object.assign(new InputError('Assistant settings changed. Try again.'), { status: 409 });
    return selected.id;
  }
  if (!settings.askForAssistant) return aiAssistant(settings.aiAssistant);
  return Response.json(
    { ok: true, assistantChoices: AI_ASSISTANTS },
    { headers: { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' } },
  );
}

export async function createTaskHandoff(
  owner: string,
  workspace: Workspace,
  task: Task,
  assistant = aiAssistant(workspace.settings.aiAssistant),
) {
  const secret = calendarConfig().CALENDAR_ACTION_SECRET || '';
  if (!secret)
    throw new InputError(
      'Task completion links need setup before handing off a task.',
    );
  const token = await calendarActionToken(
    await actionHandle(owner),
    task.id,
    'complete',
    task.updatedAt,
    secret,
  );
  if (!token) throw new InputError('This task cannot be handed off yet.');
  const handoff = codexHandoff(
    workspace,
    task,
    `${ACTIONS_ORIGIN}/api/tasks/complete?k=${encodeURIComponent(token)}`,
    assistant,
  );
  // Charge only after validation and brief creation, never for a chooser,
  // stale task or failed completion link. All handoff entry points meet here.
  if ((calendarConfig().FT_MEMBERSHIP_ENABLED === 'true' || calendarConfig().FT_TESTFLIGHT_MEMBERSHIPS === 'true')) {
    const { allowHandoff } = await import('./membership-policy');
    await allowHandoff(owner, workspace, task.id);
  }
  return handoff;
}
