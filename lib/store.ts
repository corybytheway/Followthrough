// Created by Cory McCabe
import { membershipMode } from './membership-mode';
import { env } from 'cloudflare:workers';
import {
  newAccountWorkspace,
  normalizeTaskSplitting,
  type Snapshot,
  type Workspace,
  type BusyEvent,
} from './model';
import { calendarConfig, calendarFlags } from './calendar-store';
import { hasOpenAIConnection } from './openai-connection';
import { normalizeCaptureStatus } from './capture-status';
import { emailCaptureStatus } from './email-connection';
import { plan, localDay } from './scheduler';
import { applyAction } from './actions';
import { InputError, object, text } from './validation';
type Row = { document: string; revision: number };
const flags = async (ownerId: string) => ({
  ai: await hasOpenAIConnection(ownerId),
  email: await emailCaptureStatus(ownerId),
  basecampAvailable: calendarConfig().CALENDAR_BACKGROUND_OWNER_ID === ownerId ||
    Boolean(calendarConfig().BASECAMP_CLIENT_ID && calendarConfig().BASECAMP_CLIENT_SECRET),
  emailSetupAvailable:
    calendarConfig().CALENDAR_BACKGROUND_OWNER_ID === ownerId,
  ...(await calendarFlags(ownerId)),
});

// Never persist a cached access decision. Reconcile the same first-capture
// receipt on reads so a transient Supabase outage cannot restart a trial.
async function workspaceState(ownerId: string, workspace: Workspace) {
  const { firstTrialCaptureAt, firstSandboxCaptureAt, ...state } = workspace;
  const mode = await membershipMode(env, ownerId);
  if (!mode)
    return { ...state, integrations: await flags(ownerId) };
  const membership = import('./membership')
    .then(({ readMembership }) =>
      readMembership(env, ownerId, workspace.settings.timeZone,
        mode === 'Sandbox' ? firstSandboxCaptureAt : firstTrialCaptureAt, fetch, mode),
    )
    .catch(() => {
      // D1 has already committed. Keep the workspace usable, and do not
      // misrepresent unavailable billing data as a downgrade to Free.
      console.warn('Followthrough membership unavailable. Retrying on next sync.');
      return null;
    });
  const [integrations, access] = await Promise.all([flags(ownerId), membership]);
  return { ...state, integrations, membership: access };
}

export async function readWorkspace(
  ownerId: string,
): Promise<{ workspace: Workspace; revision: number }> {
  const row = await env.DB.prepare(
    'SELECT document, revision FROM workspaces WHERE owner_id = ?',
  )
    .bind(ownerId)
    .first<Row>();
  if (!row) return { workspace: newAccountWorkspace(), revision: 0 };
  const workspace: Workspace = JSON.parse(row.document);
  workspace.tasks = workspace.tasks.map((task) =>
    normalizeTaskSplitting(normalizeCaptureStatus(task)),
  );
  return { workspace, revision: row.revision };
}
export async function snapshot(ownerId: string): Promise<Snapshot> {
  const { workspace, revision } = await readWorkspace(ownerId),
    schedule = plan(workspace);
  return {
    ...(await workspaceState(ownerId, workspace)),
    blocks: schedule.blocks,
    warnings: schedule.warnings,
    revision,
    currentDate: localDay(Date.now(), workspace.settings.timeZone),
  };
}
export async function mutate(
  ownerId: string,
  raw: unknown,
): Promise<{ state: Snapshot; result: Record<string, unknown> }> {
  const input = object(raw),
    requestId = text(input.requestId, 'Request ID', 100, true);
  // Retry storage contention against a fresh document. Action-level guards
  // still run on every pass, so a real stale edit keeps its conflict response.
  for (let attempt = 0; attempt < 4; attempt++) {
    const current = await readWorkspace(ownerId);
    if (current.workspace.recentRequests.includes(requestId))
      return { state: await snapshot(ownerId), result: { duplicate: true } };
    if (input.revision !== undefined && input.revision !== current.revision)
      throw Object.assign(
        new InputError(
          'Your plan changed in another window. Refresh and try again.',
        ),
        { status: 409 },
      );
    const at = Date.now(),
      { workspace, result } = applyAction(current.workspace, input, at),
      schedule = plan(workspace, at);
    workspace.blocks = schedule.blocks;
    workspace.plannedAt = new Date().toISOString();
    workspace.recentRequests = [
      ...workspace.recentRequests.slice(-99),
      requestId,
    ];
    // Edits, email updates without new tasks, previews, retries and failed
    // writes never start the clock. Ignore pre-rollout task history.
    if (
      workspace.tasks.length > current.workspace.tasks.length &&
      (input.action === 'capture_task' || input.action === 'capture_tasks' ||
        input.action === 'capture_email_tasks' || input.action === 'create_task')
    ) {
      const mode = await membershipMode(env, ownerId);
      if (mode === 'Sandbox') workspace.firstSandboxCaptureAt ??= workspace.plannedAt;
      if (mode === 'Production') workspace.firstTrialCaptureAt ??= workspace.plannedAt;
    }
    const payload = JSON.stringify(workspace);
    if (new TextEncoder().encode(payload).length > 1_800_000)
      throw new InputError(
        'This workspace is at its storage limit. Export your data before adding more notes.',
      );
    const saved =
      current.revision === 0
        ? await env.DB.prepare(
            'INSERT INTO workspaces (owner_id, revision, document, updated_at) VALUES (?, 1, ?, ?) ON CONFLICT (owner_id) DO NOTHING',
          )
            .bind(ownerId, payload, workspace.plannedAt)
            .run()
        : await env.DB.prepare(
            'UPDATE workspaces SET document = ?, revision = revision + 1, updated_at = ? WHERE owner_id = ? AND revision = ?',
          )
            .bind(payload, workspace.plannedAt, ownerId, current.revision)
            .run();
    if (!saved.meta.changes) {
      if (input.revision !== undefined)
        throw Object.assign(
          new InputError(
            'Your plan changed in another window. Refresh and try again.',
          ),
          { status: 409 },
        );
      continue;
    }
    return {
      state: {
        ...(await workspaceState(ownerId, workspace)),
        revision: current.revision + 1,
        warnings: schedule.warnings,
        currentDate: localDay(Date.now(), workspace.settings.timeZone),
      },
      result,
    };
  }
  throw Object.assign(
    new InputError('Your workspace is busy. Try saving again in a moment.'),
    { status: 503 },
  );
}

function calendarBusyKeys(events: BusyEvent[]) {
  return events
    .map(({ id, title, start, end, source, accountId }) =>
      JSON.stringify([source, accountId, id, title, start, end]),
    )
    .sort();
}

// Calendar imports are server-only and preserve concurrent task/manual-busy edits.
export async function saveCalendarAvailability(
  ownerId: string,
  busy: BusyEvent[],
) {
  if (busy.length > 4000)
    throw new InputError(
      'The connected calendars have too many busy periods for this workspace. Select fewer calendars.',
    );
  const imported = calendarBusyKeys(busy);
  for (let attempt = 0; attempt < 4; attempt++) {
    const { workspace: w, revision } = await readWorkspace(ownerId);
    const existing = calendarBusyKeys(w.busy.filter((event) => event.source !== 'manual'));
    const busyChanged = imported.length !== existing.length ||
      imported.some((key, index) => key !== existing[index]);
    if (busyChanged)
      w.busy = [...w.busy.filter((event) => event.source === 'manual'), ...busy];
    const now = Date.now();
    const schedule = plan(w, now);
    const blocksChanged = schedule.blocks.length !== w.blocks.length ||
      schedule.blocks.some((block, index) => {
        const previous = w.blocks[index];
        return block.id !== previous.id || block.taskId !== previous.taskId ||
          block.start !== previous.start || block.end !== previous.end || block.kind !== previous.kind;
      });
    w.blocks = schedule.blocks;
    // Provider listings can change order between reads. A no-op import should
    // leave the revision alone, even as the scheduler checks it each minute.
    if (!busyChanged && !blocksChanged)
      return { workspace: w, warnings: schedule.warnings, revision };
    w.plannedAt = new Date(now).toISOString();
    const document = JSON.stringify(w);
    if (new TextEncoder().encode(document).length > 1_800_000)
      throw new InputError(
        'The workspace is too large to import more calendar events.',
      );
    const saved =
      revision === 0
        ? await env.DB.prepare(
            'INSERT INTO workspaces (owner_id, revision, document, updated_at) VALUES (?, 1, ?, ?) ON CONFLICT(owner_id) DO NOTHING',
          )
            .bind(ownerId, document, w.plannedAt)
            .run()
        : await env.DB.prepare(
            'UPDATE workspaces SET document = ?, revision = revision + 1, updated_at = ? WHERE owner_id = ? AND revision = ?',
          )
            .bind(document, w.plannedAt, ownerId, revision)
            .run();
    if (saved.meta.changes)
      return {
        workspace: w,
        warnings: schedule.warnings,
        revision: revision + 1,
      };
  }
  throw new InputError(
    'Your tasks changed during calendar import. Sync again.',
  );
}
