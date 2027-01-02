// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  Basecamp,
  ProviderError,
  type Card,
  type Credentials,
} from './basecamp-api';
import { linkTarget } from './basecamp-send';
import {
  access,
  pausedCheck,
  readLink,
  withBasecampLock,
  type Link,
  type StepMap,
  type StepPair,
} from './basecamp-store';
import { boundedWorkers } from './bounded-workers';
import type { Step } from './model';
import { readWorkspace, mutate } from './store';
import { hasUnfinishedPrerequisites } from './task-prerequisites';
import { InputError } from './validation';

async function checked(
  owner: string,
  link: Link,
  options: {
    finished?: boolean;
    etag?: string | null;
    problem?: string;
    next?: number;
  },
) {
  await env.DB.prepare(
    `UPDATE basecamp_links SET phase=?,etag=?,problem=?,next_check=?
     ${options.finished ? ',step_plan=NULL,step_ids=NULL,step_map=NULL,pending_completion=NULL' : ''}
     WHERE owner_id=? AND task_id=? AND phase=? AND card_id=?`,
  )
    .bind(
      options.finished ? 'finished' : link.phase,
      options.etag ?? null,
      options.problem ?? null,
      options.next ?? Date.now() + (options.problem ? 300000 : 45000),
      owner,
      link.task_id,
      link.phase,
      link.card_id,
    )
    .run();
}

// Consume one completion per link. Reopening either side never reopens the other
// or immediately completes a manually reopened Followthrough task again.
export async function checkCard(
  owner: string,
  link: Link,
  credentials: Credentials,
  fetched?: { card: Card; etag: string | null },
) {
  if ((link.phase !== 'linked' && link.phase !== 'sending') || !link.card_id)
    return;
  const started = Date.now();
  const current = await readWorkspace(owner);
  const task = current.workspace.tasks.find((t) => t.id === link.task_id);
  if (
    !task ||
    task.deletedAt ||
    task.status === 'archived' ||
    task.status === 'done'
  ) {
    await checked(owner, link, { finished: true });
    return;
  }
  const client = new Basecamp(credentials, link.account_id);
  const pairs: StepMap = JSON.parse(link.step_map ?? '{}');
  const hasSteps =
    link.phase === 'linked' && task.steps.some((s) => pairs[s.id]);
  // A card's ETag alone need not reflect changes to its subtasks.
  const result =
    fetched ??
    (await client.card(linkTarget(link), hasSteps ? null : link.etag));
  if (!result) return checked(owner, link, { etag: link.etag });
  const { card } = result;
  const blocked =
    card.completed && hasUnfinishedPrerequisites(task, current.workspace.tasks);
  const finished = card.completed && !blocked;

  let steps: Step[] | undefined;
  const outgoing: { pair: StepPair; done: boolean }[] = [];
  if (hasSteps) {
    const remote = await client.steps(card).catch((error) => {
      // Losing access to the separate list must not pause an accessible card.
      if (
        finished ||
        (error instanceof ProviderError && [403, 404].includes(error.httpCode))
      )
        return card.steps ?? [];
      throw error;
    });
    const states = new Map(
      remote
        .filter((s) => s.status === undefined || s.status === 'active')
        .map((s) => [String(s.id), s.completed]),
    );
    for (const [index, step] of task.steps.entries()) {
      const pair = pairs[step.id];
      if (!pair) continue;
      const id = typeof pair === 'string' ? pair : pair.id;
      const done = states.get(id);
      if (typeof done !== 'boolean') continue;
      // A checkbox has two states. If the apps disagree, only one side
      // changed from the last shared value. Older pairs start from Basecamp.
      if (typeof pair === 'string' || pair.done !== done) {
        pairs[step.id] = { id, done };
        if (step.done !== done) {
          steps ??= task.steps.slice();
          steps[index] = { ...step, done };
        }
      } else if (!card.completed && step.done !== done) {
        outgoing.push({ pair, done: step.done });
      }
    }
  }
  // Apply incoming changes together before attempting any external write.
  let revision = current.revision;
  if (steps || finished) {
    const saved = await mutate(owner, {
      action: steps ? 'update_task' : 'complete_task',
      task: { steps, status: finished ? 'done' : undefined },
      id: task.id,
      revision,
      requestId: crypto.randomUUID(),
    });
    revision = saved.state.revision;
  }
  let problem = blocked
    ? 'Basecamp is done. Finish the blocking tasks in Followthrough first.'
    : undefined;
  try {
    for (const { pair, done } of outgoing) {
      // A local edit or a long batch can leave the remaining writes stale.
      if (Date.now() - started > 15000) break;
      const latest = await env.DB.prepare(
        'SELECT revision FROM workspaces WHERE owner_id=?',
      )
        .bind(owner)
        .first<{ revision: number }>();
      if (latest?.revision !== revision) break;
      try {
        await client.setStepCompletion(pair.id, done);
        pair.done = done;
      } catch (error) {
        if (
          !(
            error instanceof ProviderError &&
            [403, 404, 422].includes(error.httpCode)
          )
        )
          throw error;
        problem =
          'Couldn’t update a subtask. Check your permissions in Basecamp.';
      }
    }
  } finally {
    // Retain confirmed changes even if a later write timed out or was rate limited.
    if (hasSteps && !finished) {
      const saved = JSON.stringify(pairs);
      if (saved !== link.step_map)
        await env.DB.prepare(
          "UPDATE basecamp_links SET step_map=? WHERE owner_id=? AND task_id=? AND card_id=? AND phase='linked' AND step_map=?",
        )
          .bind(saved, owner, link.task_id, link.card_id, link.step_map)
          .run();
    }
  }
  await checked(owner, link, {
    finished,
    etag: card.completed ? null : result.etag,
    problem,
  });
}

// The existing private timer fires even for workspaces without a connected
// calendar. Bound provider requests and rotate by the oldest due check.
export async function checkBasecampLinks() {
  // Local retention must not depend on Basecamp access. A denied card can be
  // paused indefinitely. Only interrupted transfers hold a checklist, and
  // this statement checks the latest workspace without calling the provider.
  await env.DB.prepare(
    `UPDATE basecamp_links
     SET phase='finished',step_plan=NULL,step_ids=NULL,step_map=NULL,pending_completion=NULL,
         etag=NULL,problem=NULL
     WHERE phase='sending' AND NOT EXISTS (
       SELECT 1 FROM workspaces w, json_each(w.document, '$.tasks') t
       WHERE w.owner_id=basecamp_links.owner_id
         AND json_extract(t.value, '$.id')=basecamp_links.task_id
         AND json_extract(t.value, '$.deletedAt') IS NULL
         AND json_extract(t.value, '$.status') NOT IN ('done','archived')
     )`,
  ).run();
  const { results } = await env.DB.prepare(
    "SELECT owner_id,task_id FROM basecamp_links WHERE phase IN ('linked','sending') AND card_id IS NOT NULL AND next_check<=? ORDER BY next_check,linked_at LIMIT 12",
  )
    .bind(Date.now())
    .all<{ owner_id: string; task_id: string }>();
  const groups = new Map<string, string[]>();
  for (const row of results) {
    const tasks = groups.get(row.owner_id) ?? [];
    tasks.push(row.task_id);
    groups.set(row.owner_id, tasks);
  }
  const started = Date.now();
  await boundedWorkers([...groups], 3, async ([owner, tasks]) => {
    try {
      await withBasecampLock(
        owner,
        async () => {
          let credentials: Credentials | undefined;
          for (const task of tasks) {
            if (Date.now() - started > 17500) break;
            const link = await readLink(owner, task);
            if (
              (link?.phase !== 'linked' && link?.phase !== 'sending') ||
              link.next_check > Date.now()
            )
              continue;
            try {
              credentials ??= await access(owner);
              await checkCard(owner, link, credentials);
            } catch (error) {
              const problem =
                error instanceof InputError
                  ? error.message
                  : 'Couldn’t check this card. Followthrough will try again.';
              // Stop automatic checks for an inaccessible item until a manual
              // board verification or reconnect. Never interpret lost access as Done.
              const paused =
                error instanceof ProviderError &&
                [401, 403, 404].includes(error.httpCode);
              await checked(owner, link, {
                problem,
                next: paused ? pausedCheck : undefined,
              });
              if (error instanceof ProviderError && error.httpCode === 429) {
                const next =
                  Date.now() + 1000 * Math.max(60, error.retryAfterSeconds);
                await env.DB.prepare(
                  "UPDATE basecamp_links SET next_check=MAX(next_check,?) WHERE owner_id=? AND phase IN ('linked','sending')",
                )
                  .bind(next, owner)
                  .run();
                break;
              }
            }
          }
        },
        0,
      );
    } catch {
      // A concurrent send or disconnect owns the lease. Retry on the next tick.
    }
  });
}
