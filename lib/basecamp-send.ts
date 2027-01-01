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

const normalized = (title: string) =>
  title.trim().replace(/\s+/g, ' ').toLowerCase();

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
  const board = await provider.destination(boardId, iosTriage);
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

export async function sendCard(
  owner: string,
  task: Task,
  plan: Awaited<ReturnType<typeof planCard>>,
  lease: BasecampLease,
) {
  const { provider, accountId, projectId, boardId, fields, columnId, preview } =
    plan;
  // Distinct positions get distinct keys even when their titles are identical.
  const steps = preview.steps.map(({ title, done }) => ({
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
    if (
      error instanceof ProviderError &&
      error.httpCode >= 400 &&
      error.httpCode < 500 &&
      error.httpCode !== 408 &&
      error.httpCode !== 409
    ) {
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
  const saved = await env.DB.prepare(
    `UPDATE basecamp_links SET card_id=?,phase=?,step_plan=?
     WHERE owner_id=? AND task_id=? AND phase='creating'
       AND EXISTS (SELECT 1 FROM basecamp_locks WHERE owner_id=? AND token=?)`,
  )
    .bind(
      cardId,
      steps.length ? 'sending' : 'linked',
      encrypted,
      owner,
      task.id,
      owner,
      lease.token,
    )
    .run();
  if (!saved.meta.changes)
    throw conflict('The Basecamp link changed. Refresh the task.');
  if (steps.length)
    await sendSteps(owner, task.id, provider, cardId, lease, steps, []);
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
  const sent: string[] = JSON.parse(link.step_ids ?? '[]');
  const remote = await provider.steps(card);
  let recovered: Card['steps'][number] | undefined;
  if (link.pending_completion) {
    // Basecamp may have completed the step before the response was lost.
    recovered = remote.find(
      (step) => String(step.id) === link.pending_completion,
    );
    if (!recovered || sent.pop() !== link.pending_completion)
      throw conflict(
        'The pending subtask changed. Check the card in Basecamp.',
      );
  } else {
    // Only the next unacknowledged create could have landed without an ID.
    // Do not reuse earlier occurrences, or match later steps by title.
    const next = steps[sent.length];
    if (!next) throw conflict('Check the subtasks in Basecamp.');
    const candidates = remote.filter(
      (step) =>
        !sent.includes(String(step.id)) &&
        normalized(step.title) === normalized(next.title),
    );
    if (candidates.length > 1)
      throw conflict(
        'Several subtasks match the interrupted step. Check the card in Basecamp.',
      );
    recovered = candidates[0];
  }
  await sendSteps(
    owner,
    link.task_id,
    provider,
    id(card.id),
    lease,
    steps,
    sent,
    recovered,
  );
}

async function sendSteps(
  owner: string,
  taskId: string,
  provider: Basecamp,
  cardId: string,
  lease: BasecampLease,
  steps: ApprovedStep[],
  sent: string[],
  recovered?: Card['steps'][number],
) {
  // Keep the pending ID until its checkmark is confirmed. The lease token
  // prevents a late response from overwriting a subsequent writer's progress.
  async function checkpoint(pending: string | null) {
    await lease.renew();
    const finished = sent.length === steps.length && !pending;
    const result = await env.DB.prepare(
      `UPDATE basecamp_links SET step_ids=?,pending_completion=?,
         step_plan=CASE WHEN ? THEN NULL ELSE step_plan END,
         phase=?,next_check=0,etag=NULL,problem=NULL
       WHERE owner_id=? AND task_id=? AND card_id=? AND phase='sending'
         AND EXISTS (SELECT 1 FROM basecamp_locks WHERE owner_id=? AND token=?)`,
    )
      .bind(
        finished ? null : JSON.stringify(sent),
        pending,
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

  while (sent.length < steps.length) {
    const step = steps[sent.length];
    await lease.renew();
    const stepId = recovered
      ? id(recovered.id)
      : await provider.addStep(cardId, step.title, step.key);
    const check = step.done && !recovered?.completed;
    recovered = undefined;
    sent.push(stepId);
    await checkpoint(check ? stepId : null);
    if (check) {
      await lease.renew();
      await provider.completeStep(stepId);
      await checkpoint(null);
    }
  }
}
