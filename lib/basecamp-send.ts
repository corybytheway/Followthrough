// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  Basecamp,
  id,
  ProviderError,
  type Card,
  type CardFields,
  type Credentials,
  type Destination,
} from './basecamp-api';
import {
  approvedSteps,
  conflict,
  sealSteps,
  type ApprovedStep,
  type BasecampLease,
  type Link,
} from './basecamp-store';
import { hash } from './calendar-security';
import type { Task } from './model';

function richText(raw: string) {
  return raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replace(/\r?\n/g, '<br>');
}

export function linkTarget(link: Link): Destination {
  return {
    accountId: link.account_id,
    projectId: link.project_id,
    cardId: id(link.card_id),
  };
}

// Only the saved task can supply card content. The server rechecks the same
// destination and draft fingerprint when Create is pressed.
export async function planCard(
  credentials: Credentials,
  task: Task,
  input: Record<string, unknown>,
  iosTriage = false,
) {
  const accountId = id(input.accountId);
  const provider = new Basecamp(credentials, accountId);
  const account = credentials.accounts.find((a) => a.id === accountId)!.name;
  const boardId = id(input.boardId);
  // The picker and preview use different Basecamp requests. Check the project
  // the user actually selected, including when there is no preferred board.
  if (!input.projectId)
    throw conflict('Reload the project list before sending to Basecamp.');
  const projectId = id(input.projectId);
  const board = await provider.destination(boardId, iosTriage);
  if (board.projectId !== projectId)
    throw conflict(
      'The Card Table moved to another project. Reload and review the destination.',
    );
  if (
    iosTriage &&
    credentials.preferred?.boardId === boardId &&
    (accountId !== credentials.preferred.accountId ||
      board.projectId !== credentials.preferred.projectId)
  )
    throw conflict(
      'The iOS App board moved. Check its project in Basecamp settings.',
    );
  const notes = task.notes.trim();
  const source = input.includeSource === true ? task.source : '';
  const fields: CardFields = { title: task.title };
  if (task.dueDate) fields.due_on = task.dueDate;
  if (notes || source)
    fields.content = [
      notes ? '<div>' + richText(notes) + '</div>' : '',
      source
        ? '<div><strong>Original input</strong><br>' +
          richText(source) +
          '</div>'
        : '',
    ].join('');
  const preview = {
    account,
    project: board.project,
    board: board.board,
    column: board.column,
    title: task.title,
    notes,
    source,
    dueDate: task.dueDate,
    steps: task.steps.map(({ id, title, done }) => ({ id, title, done })),
    // Earlier native builds decode these fields even for a new card.
    existing: false,
    keepsDate: false,
    keepsNotes: false,
    keptSteps: 0,
  };
  const fingerprint = await hash(
    JSON.stringify([
      task.id,
      task.updatedAt,
      accountId,
      board.projectId,
      boardId,
      board.columnId,
      preview,
    ]),
  );
  return {
    provider,
    accountId,
    projectId: board.projectId,
    boardId,
    columnId: board.columnId,
    fields,
    preview: { ...preview, fingerprint },
  };
}

// The acknowledged IDs are ordered by checklist position. While a create is
// in flight, also retain its replay deadline. Zero means keys were unsupported.
type StepProgress = { ids: string[]; replayUntil?: number };

function startingStep(provider: Basecamp, ids: string[]): StepProgress {
  // Basecamp remembers a key for one hour. Leave time for the request itself.
  return {
    ids,
    replayUntil: provider.supportsReplay ? Date.now() + 59 * 60_000 : 0,
  };
}

export async function sendCard(
  owner: string,
  task: Task,
  plan: Awaited<ReturnType<typeof planCard>>,
  lease: BasecampLease,
) {
  const { provider, accountId, projectId, boardId, fields, columnId, preview } =
    plan;
  // Distinct positions get distinct keys even when their titles are identical.
  const steps = preview.steps.map(({ id, title, done }) => ({
    id,
    title,
    done,
    key: crypto.randomUUID(),
  }));
  const encrypted = steps.length
    ? await sealSteps(owner, task.id, steps)
    : null;
  await lease.renew();
  // Reserve before the first write. A timeout must never trigger a duplicate.
  const reserved = await env.DB.prepare(
    "INSERT INTO basecamp_links (owner_id,task_id,local_project,account_id,project_id,board_id,phase,linked_at,next_check) VALUES (?,?,?,?,?,?,'creating',?,0) ON CONFLICT DO NOTHING",
  )
    .bind(
      owner,
      task.id,
      task.projectId,
      accountId,
      projectId,
      boardId,
      Date.now(),
    )
    .run();
  if (!reserved.meta.changes)
    throw conflict('This task already has a Basecamp link.');
  let cardId: string;
  try {
    cardId = await provider.create(columnId, fields);
  } catch (error) {
    if (error instanceof ProviderError && error.createRejected) {
      await env.DB.prepare(
        `DELETE FROM basecamp_links WHERE owner_id=? AND task_id=? AND phase='creating'
          AND EXISTS (SELECT 1 FROM basecamp_locks WHERE owner_id=? AND token=?)`,
      )
        .bind(owner, task.id, owner, lease.token)
        .run();
    }
    throw error;
  }
  await lease.renew();
  const progress = startingStep(provider, []);
  const saved = await env.DB.prepare(
    `UPDATE basecamp_links SET card_id=?,phase=?,step_plan=?,step_ids=?
     WHERE owner_id=? AND task_id=? AND phase='creating'
       AND EXISTS (SELECT 1 FROM basecamp_locks WHERE owner_id=? AND token=?)`,
  )
    .bind(
      cardId,
      steps.length ? 'sending' : 'linked',
      encrypted,
      steps.length ? JSON.stringify(progress) : null,
      owner,
      task.id,
      owner,
      lease.token,
    )
    .run();
  if (!saved.meta.changes)
    throw conflict('The Basecamp link changed. Refresh the task.');
  if (steps.length)
    await sendSteps(owner, task.id, provider, cardId, lease, steps, progress);
}

// A retry can address only the confirmed card. Never rebuild the checklist
// from the current task, since its contents may have changed since review.
export async function resumeSteps(
  owner: string,
  provider: Basecamp,
  link: Link,
  card: Card,
  lease: BasecampLease,
) {
  const steps = await approvedSteps(owner, link);
  const saved: StepProgress | string[] = JSON.parse(link.step_ids ?? '[]');
  // Pre-upgrade rows recorded IDs but no proof of safe replay.
  const progress = Array.isArray(saved)
    ? { ids: saved, replayUntil: 0 }
    : saved;
  let pending: Card['steps'][number] | undefined;
  if (link.pending_completion) {
    const remote = await provider.steps(card);
    pending = remote.find((s) => String(s.id) === link.pending_completion);
    if (!pending || progress.ids.at(-1) !== link.pending_completion)
      throw conflict(
        'The pending subtask changed. Check the card in Basecamp.',
      );
  } else if (progress.replayUntil !== undefined) {
    // A teammate can create or rename steps at any time. A title match is
    // never permission to check a step. Only replay the original request.
    if (!provider.supportsReplay || Date.now() >= progress.replayUntil)
      throw conflict(
        'Couldn’t confirm the last subtask. Finish the checklist in Basecamp.',
      );
  }
  await sendSteps(
    owner,
    link.task_id,
    provider,
    id(card.id),
    lease,
    steps,
    progress,
    true,
    pending,
  );
}

async function sendSteps(
  owner: string,
  taskId: string,
  provider: Basecamp,
  cardId: string,
  lease: BasecampLease,
  steps: ApprovedStep[],
  progress: StepProgress,
  resuming = false,
  pending?: Card['steps'][number],
) {
  const { ids } = progress;
  // Acknowledge one step and reserve the next in one write. A late response
  // cannot overwrite another writer's progress or revive a completed task.
  async function checkpoint(
    next: StepProgress,
    pendingId: string | null = null,
  ) {
    await lease.renew();
    const finished = ids.length === steps.length && !pendingId;
    // Save the reviewed checkmarks, including on retries after local edits.
    const stepMap =
      finished && steps.every((step) => step.id)
        ? Object.fromEntries(
            ids.map((id, i) => [steps[i].id, { id, done: steps[i].done }]),
          )
        : null;
    const result = await env.DB.prepare(
      `UPDATE basecamp_links SET step_ids=?,step_map=?,pending_completion=?,
         step_plan=CASE WHEN ? THEN NULL ELSE step_plan END,
         phase=?,next_check=0,etag=NULL,problem=NULL
       WHERE owner_id=? AND task_id=? AND card_id=? AND phase='sending'
         AND EXISTS (SELECT 1 FROM basecamp_locks WHERE owner_id=? AND token=?)`,
    )
      .bind(
        finished ? null : JSON.stringify(next),
        stepMap && JSON.stringify(stepMap),
        pendingId,
        Number(finished),
        finished ? 'linked' : 'sending',
        owner,
        taskId,
        cardId,
        owner,
        lease.token,
      )
      .run();
    if (!result.meta.changes)
      throw conflict('The Basecamp link changed. Refresh the task.');
  }

  let replay = resuming && !pending && progress.replayUntil !== undefined;
  if (pending && !pending.completed) {
    await lease.renew();
    await provider.setStepCompletion(id(pending.id), true);
  }
  if (resuming && !replay) {
    // A confirmed checkmark or definite rejection leaves no create in flight.
    await checkpoint(startingStep(provider, ids));
  }

  while (ids.length < steps.length) {
    const step = steps[ids.length];
    await lease.renew();
    let created;
    try {
      created = await provider.addStep(cardId, step.title, step.key);
    } catch (error) {
      if (!replay && error instanceof ProviderError && error.createRejected)
        await checkpoint({ ids });
      throw error;
    }
    replay = false;
    ids.push(created.id);
    if (step.done && !created.completed) {
      await checkpoint({ ids }, created.id);
      await lease.renew();
      await provider.setStepCompletion(created.id, true);
    }
    await checkpoint(startingStep(provider, ids));
  }
}
