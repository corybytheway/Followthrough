// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  Basecamp,
  id,
  ProviderError,
  type CardFields,
  type Credentials,
  type Destination,
} from './basecamp-api';
import { conflict, type Link } from './basecamp-store';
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

function newSteps(task: Task, titles = new Set<string>()) {
  return task.steps
    .filter((step) => {
      const key = normalized(step.title);
      if (titles.has(key)) return false;
      titles.add(key);
      return true;
    })
    .map(({ title, done }) => ({ title, done }));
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
    steps: newSteps(task),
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
) {
  const { provider, accountId, projectId, boardId, fields, columnId, preview } =
    plan;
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
        "DELETE FROM basecamp_links WHERE owner_id=? AND task_id=? AND phase='creating'",
      )
        .bind(owner, task.id)
        .run();
    }
    throw error;
  }
  await env.DB.prepare(
    "UPDATE basecamp_links SET card_id=?,phase='sending' WHERE owner_id=? AND task_id=?",
  )
    .bind(cardId, owner, task.id)
    .run();
  await sendSteps(owner, task, provider, cardId, preview.steps);
}

// Recovery is limited to a creation interrupted between subtask writes.
// Never take a destination from the caller or change the card's own fields.
export async function resumeSteps(
  owner: string,
  task: Task,
  provider: Basecamp,
  link: Link,
) {
  const target = linkTarget(link);
  const result = await provider.card(target);
  if (!result || result.card.completed)
    throw conflict('The card is no longer open.');
  const steps = await provider.steps(result.card);
  const missing = newSteps(
    task,
    new Set(steps.map((s) => normalized(s.title))),
  );
  const pending = steps.find(
    (s) => String(s.id) === link.pending_completion && !s.completed,
  );
  await sendSteps(
    owner,
    task,
    provider,
    target.cardId,
    missing,
    pending ? link.pending_completion : null,
  );
}

async function sendSteps(
  owner: string,
  task: Task,
  provider: Basecamp,
  cardId: string,
  steps: ReturnType<typeof newSteps>,
  pendingCompletion?: string | null,
) {
  const pending = async (stepId: string | null) => {
    await env.DB.prepare(
      "UPDATE basecamp_links SET pending_completion=?,phase='sending' WHERE owner_id=? AND task_id=?",
    )
      .bind(stepId, owner, task.id)
      .run();
  };
  if (pendingCompletion) {
    await provider.completeStep(pendingCompletion);
    await pending(null);
  }
  for (const step of steps) {
    const stepId = await provider.addStep(cardId, step.title);
    if (step.done) {
      await pending(stepId);
      await provider.completeStep(stepId);
      await pending(null);
    }
  }
  await env.DB.prepare(
    "UPDATE basecamp_links SET phase='linked',pending_completion=NULL,next_check=0,etag=NULL,problem=NULL WHERE owner_id=? AND task_id=?",
  )
    .bind(owner, task.id)
    .run();
}
