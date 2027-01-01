// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import { Basecamp, cardUrl, id, isIOSApp } from './basecamp-api';
import { linkTarget, planCard, resumeSteps, sendCard } from './basecamp-send';
import {
  access,
  callbackURL,
  configured,
  conflict,
  disconnectBasecamp,
  findPreferredBoard,
  ownerSetupAllowed,
  readLink,
  registerClient,
  startBasecamp,
  storedCredentials,
  usesIOSTriage,
  withBasecampLock,
  type BasecampLease,
} from './basecamp-store';
import { checkCard } from './basecamp-sync';
import { readWorkspace } from './store';
import { InputError, object, text } from './validation';

async function status(owner: string, taskId: string, project: string | null) {
  const credentials = await storedCredentials(owner);
  const link = await readLink(owner, taskId);
  const last =
    project && credentials
      ? await env.DB.prepare(
          "SELECT account_id,board_id FROM basecamp_links WHERE owner_id=? AND local_project=? AND board_id IS NOT NULL AND phase IN ('linked','finished') ORDER BY linked_at DESC LIMIT 1",
        )
          .bind(owner, project)
          .first<{ account_id: string; board_id: string }>()
      : null;
  return {
    configured: await configured(owner),
    canSetUp: ownerSetupAllowed(owner),
    iosTriage: usesIOSTriage(owner),
    accounts: credentials?.accounts ?? [],
    defaultAccount: credentials?.preferred?.accountId ?? last?.account_id,
    defaultBoard: credentials?.preferred?.boardId ?? last?.board_id,
    link: link
      ? {
          url: link.card_id ? cardUrl(linkTarget(link)) : null,
          phase: link.phase,
          problem: link.problem,
        }
      : null,
  };
}

async function activeTask(owner: string, taskId: string, stamp: unknown) {
  const { workspace } = await readWorkspace(owner);
  const task = workspace.tasks.find((t) => t.id === taskId);
  if (
    !task ||
    task.deletedAt ||
    task.status === 'archived' ||
    task.status === 'done' ||
    task.updatedAt !== stamp
  )
    throw conflict(
      'The task changed. Open the latest version before sending it to Basecamp.',
    );
  return task;
}

async function dispatch(
  owner: string,
  input: Record<string, unknown>,
  web: boolean,
  lease?: BasecampLease,
) {
  const action = input.action;
  if (action === 'connection') {
    const credentials = await storedCredentials(owner);
    return {
      canSetUp: ownerSetupAllowed(owner),
      configured: await configured(owner),
      callback: web ? callbackURL() : undefined,
      connected: !!credentials,
      iosTriage: usesIOSTriage(owner),
      destination: credentials?.preferred,
    };
  }
  if (web && action === 'register') {
    await registerClient(owner, input);
    return { authorizeUrl: await startBasecamp(owner) };
  }
  if (web && action === 'verifyBoard') {
    return {
      destination: await findPreferredBoard(owner, await access(owner)),
    };
  }
  if (action === 'connect') return { authorizeUrl: await startBasecamp(owner) };
  if (action === 'disconnect') {
    await disconnectBasecamp(owner);
    return {
      configured: await configured(owner),
      canSetUp: ownerSetupAllowed(owner),
      accounts: [],
      link: null,
    };
  }
  if (action === 'boards') {
    const provider = new Basecamp(await access(owner), id(input.accountId));
    const boards = await provider.boards();
    return {
      boards: usesIOSTriage(owner)
        ? boards.filter((b) => isIOSApp(b.title))
        : boards,
    };
  }
  const taskId = text(input.taskId, 'Task ID', 100, true);
  const { workspace } = await readWorkspace(owner);
  const task = workspace.tasks.find((t) => t.id === taskId);
  if (!task || task.deletedAt)
    throw conflict('This task is no longer available.');
  const latest = () => status(owner, taskId, task.projectId);
  if (action === 'status') return latest();
  const link = await readLink(owner, taskId);
  if (action === 'unlink') {
    if (
      link &&
      (link.card_id ? cardUrl(linkTarget(link)) : '') !== input.cardUrl
    )
      throw conflict('The link changed. Refresh and try again.');
    await env.DB.prepare(
      'DELETE FROM basecamp_links WHERE owner_id=? AND task_id=?',
    )
      .bind(owner, taskId)
      .run();
    return latest();
  }
  if (
    action === 'check' &&
    (link?.phase === 'linked' || link?.phase === 'sending')
  ) {
    await checkCard(owner, link, await access(owner));
    return latest();
  }
  if (!lease) throw conflict('Retry the Basecamp action.');
  if (action === 'resume') {
    if (
      link?.phase !== 'sending' ||
      !link.board_id ||
      !link.card_id ||
      input.cardUrl !== cardUrl(linkTarget(link))
    ) {
      throw conflict('No interrupted card creation to resume.');
    }
    await activeTask(owner, taskId, input.expectedUpdatedAt);
    const credentials = await access(owner);
    const provider = new Basecamp(credentials, link.account_id);
    const result = await provider.card(linkTarget(link));
    if (!result) throw conflict('Could not read the Basecamp card.');
    if (result.card.completed)
      await checkCard(owner, link, credentials, result);
    else await resumeSteps(owner, provider, link, result.card, lease);
    return latest();
  }
  if (action !== 'preview' && action !== 'send')
    throw new InputError('Choose a Basecamp action.');
  if (input.cardUrl)
    throw new InputError('Followthrough only creates new cards.');
  if (link) throw conflict('This task already has a Basecamp link.');
  const current = await activeTask(owner, taskId, input.expectedUpdatedAt);
  const plan = await planCard(
    await access(owner),
    current,
    input,
    usesIOSTriage(owner),
  );
  if (action === 'preview') return { preview: plan.preview };
  if (plan.preview.fingerprint !== input.fingerprint)
    throw conflict(
      'The destination or task changed. Reload the card before sending.',
    );
  await activeTask(owner, taskId, input.expectedUpdatedAt);
  await sendCard(owner, current, plan, lease);
  return latest();
}

export async function basecampResponse(
  owner: string,
  raw: unknown,
  web = false,
) {
  const input = object(raw);
  // Task details and Settings read local state on open. They neither rotate
  // credentials nor write links, so they must not block the completion timer.
  const result =
    input.action === 'status' || input.action === 'connection'
      ? await dispatch(owner, input, web)
      : await withBasecampLock(
          owner,
          (lease) => dispatch(owner, input, web, lease),
          // A retry must never queue behind an in-flight transfer.
          input.action === 'resume' ? 0 : undefined,
        );
  return Response.json(result, {
    headers: { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' },
  });
}
