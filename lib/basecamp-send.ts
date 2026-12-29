// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  Basecamp,
  cardUrl,
  id,
  parseCardUrl,
  ProviderError,
  type CardFields,
  type Credentials,
  type Destination,
} from './basecamp-api';
import { conflict, type Link } from './basecamp-store';
import { hash } from './calendar-security';
import type { Task } from './model';
import { InputError, text } from './validation';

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

// The preview and write are built from the same saved task, never a client-supplied
// brief. Assistant prompts, private completion URLs and calendar blocks stay local.
export async function planCard(
  credentials: Credentials,
  task: Task,
  link: Link | null,
  input: Record<string, unknown>,
  iosTriage = false,
) {
  const existing = input.cardUrl
    ? parseCardUrl(text(input.cardUrl, 'Card URL', 2000, true))
    : null;
  if (
    link &&
    (!existing ||
      !link.card_id ||
      cardUrl(linkTarget(link)) !== cardUrl(existing))
  )
    throw conflict(
      'This task already has a Basecamp link. Review it before choosing another card.',
    );
  if (link?.phase === 'finished')
    throw conflict('Unlink the completed card before sending this task again.');
  const accountId = existing?.accountId ?? id(input.accountId);
  const provider = new Basecamp(credentials, accountId);
  const account = credentials.accounts.find((a) => a.id === accountId)!.name;
  const boardId = existing ? null : id(input.boardId);
  const board = boardId ? await provider.destination(boardId, iosTriage) : null;
  if (
    iosTriage &&
    board &&
    credentials.preferred?.boardId === boardId &&
    (accountId !== credentials.preferred.accountId ||
      board.projectId !== credentials.preferred.projectId)
  )
    throw conflict(
      'The iOS App board moved. Check its project in Basecamp settings.',
    );
  const card = existing ? (await provider.card(existing))!.card : null;
  if (card?.completed)
    throw new InputError(
      'This Basecamp card is already complete. Choose an open card.',
    );
  const projectId = existing?.projectId ?? board!.projectId;
  const existingSteps = card ? await provider.steps(card) : [];
  const titles = new Set(existingSteps.map((s) => normalized(s.title)));
  const steps = task.steps
    .filter((step) => {
      const key = normalized(step.title);
      if (titles.has(key)) return false;
      titles.add(key);
      return true;
    })
    .map(({ title, done }) => ({ title, done }));
  const keepsNotes = !!card?.content
    ?.replace(/<\/?(?:br|div|p)\s*\/?>|&nbsp;/gi, '')
    .trim();
  const notes = keepsNotes ? '' : task.notes.trim();
  const source = !keepsNotes && input.includeSource === true ? task.source : '';
  const fields: CardFields = {};
  if (!card) fields.title = task.title;
  if (!card?.due_on && task.dueDate) fields.due_on = task.dueDate;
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
    project: card?.bucket.name ?? board!.project,
    board: board?.board ?? null,
    column: card?.parent.title ?? board!.column,
    title: card?.title ?? task.title,
    existing: !!card,
    notes,
    source,
    keepsNotes,
    dueDate: card?.due_on ?? task.dueDate,
    keepsDate: !!card?.due_on,
    steps,
    keptSteps: existingSteps.length,
    markComplete:
      existingSteps.find(
        (s) => String(s.id) === link?.pending_completion && !s.completed,
      )?.title ?? null,
  };
  const fingerprint = await hash(
    JSON.stringify([
      task.id,
      task.updatedAt,
      accountId,
      projectId,
      boardId,
      board?.columnId,
      existing?.cardId,
      card?.updated_at,
      preview,
    ]),
  );
  return {
    provider,
    accountId,
    projectId,
    boardId,
    columnId: board?.columnId,
    existing,
    fields,
    preview: { ...preview, fingerprint },
  };
}

type Plan = Awaited<ReturnType<typeof planCard>>;

export async function sendCard(
  owner: string,
  task: Task,
  link: Link | null,
  plan: Plan,
) {
  const {
    provider,
    accountId,
    projectId,
    boardId,
    existing,
    fields,
    columnId,
    preview,
  } = plan;
  let cardId = existing?.cardId;
  if (!link) {
    // Reserve before the first network write. A timed-out create is ambiguous,
    // so a retry must resolve the card instead of blindly creating a second one.
    const reserved = await env.DB.prepare(
      'INSERT INTO basecamp_links (owner_id,task_id,local_project,account_id,project_id,board_id,card_id,phase,linked_at,next_check) VALUES (?,?,?,?,?,?,?,?,?,0) ON CONFLICT DO NOTHING',
    )
      .bind(
        owner,
        task.id,
        task.projectId,
        accountId,
        projectId,
        boardId,
        cardId ?? null,
        cardId ? 'sending' : 'creating',
        Date.now(),
      )
      .run();
    if (!reserved.meta.changes)
      throw conflict('This card or task is already linked in Followthrough.');
  }
  if (!cardId) {
    try {
      cardId = await provider.create(columnId!, fields);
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
  } else if (Object.keys(fields).length) {
    // Only missing fields. Never send a title, assignees, position or existing body.
    await provider.update(cardId, fields);
  }

  const pending = async (stepId: string | null) => {
    await env.DB.prepare(
      "UPDATE basecamp_links SET pending_completion=?,phase='sending' WHERE owner_id=? AND task_id=?",
    )
      .bind(stepId, owner, task.id)
      .run();
  };
  if (link?.pending_completion && preview.markComplete) {
    await provider.completeStep(link.pending_completion);
    await pending(null);
  }
  for (const step of preview.steps) {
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
