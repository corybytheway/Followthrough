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
} from './basecamp-store';
import { boundedWorkers } from './bounded-workers';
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
     ${options.finished ? ',step_plan=NULL,step_ids=NULL,pending_completion=NULL' : ''}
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
  const result =
    fetched ??
    (await new Basecamp(credentials, link.account_id).card(
      linkTarget(link),
      link.etag,
    ));
  // A column label, subtask count or archived recording is never proof of completion.
  if (!result || !result.card.completed) {
    await checked(owner, link, { etag: result ? result.etag : link.etag });
    return;
  }
  if (hasUnfinishedPrerequisites(task, current.workspace.tasks)) {
    // Don't cache this Done response. Completion needs another attempt.
    await checked(owner, link, {
      problem:
        'Basecamp is done. Finish the blocking tasks in Followthrough first.',
    });
    return;
  }
  await mutate(owner, {
    action: 'complete_task',
    id: task.id,
    revision: current.revision,
    requestId: crypto.randomUUID(),
  });
  await checked(owner, link, { finished: true });
}

// The existing private timer fires even for workspaces without a connected
// calendar. Bound provider requests and rotate by the oldest due check.
export async function checkBasecampLinks() {
  // Local retention must not depend on Basecamp access. A denied card can be
  // paused indefinitely. Only interrupted transfers hold a checklist, and
  // this statement checks the latest workspace without calling the provider.
  await env.DB.prepare(
    `UPDATE basecamp_links
     SET phase='finished',step_plan=NULL,step_ids=NULL,pending_completion=NULL,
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
