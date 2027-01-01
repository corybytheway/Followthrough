// Created by Cory McCabe
import { membershipMode } from './membership-mode';
import { env } from 'cloudflare:workers';
import type { Workspace } from './model';
import { readMembership, consumeFreeUse } from './membership';
import { readWorkspace } from './store';
import { InputError } from './validation';

const unavailable = () =>
  Object.assign(
    new InputError('We couldn’t verify your membership. Please try again.'),
    { status: 503 },
  );

async function access(owner: string, workspace: Workspace) {
  const mode = await membershipMode(env, owner);
  if (!mode) return;
  const membership = await readMembership(
    env,
    owner,
    workspace.settings.timeZone,
    mode === 'Sandbox'
      ? workspace.firstSandboxCaptureAt
      : workspace.firstTrialCaptureAt,
    fetch,
    mode,
  ).catch(() => null);
  if (!membership) throw unavailable();
  return membership;
}

export async function allowForwarding(owner: string, managed = false) {
  const { workspace } = await readWorkspace(owner);
  const membership = await access(owner, workspace);
  // Shared and managed addresses always require a current entitlement, even
  // before public rollout. A missing enrollment never grants access.
  if (managed) return membership?.features.emailForwarding === true;
  // An existing beta forwarder may deliver the first successful trial capture.
  return (
    !membership ||
    membership.status === 'eligible' ||
    membership.features.emailForwarding
  );
}

export async function allowHandoff(
  owner: string,
  workspace: Workspace,
  taskID: string,
) {
  const membership = await access(owner, workspace);
  if (membership?.status !== 'free') return;
  const accepted = await consumeFreeUse(
    env,
    owner,
    workspace.settings.timeZone,
    'handoff',
    taskID,
    fetch,
    membership.sandbox ? 'Sandbox' : 'Production',
  ).catch(() => {
    throw unavailable();
  });
  if (!accepted)
    throw Object.assign(
      new InputError(
        'You’ve used today’s Do This For Me handoff. Reopen the same task or choose a new one tomorrow.',
      ),
      { status: 429 },
    );
}

export async function captureMeter(
  owner: string,
  workspace: Workspace,
  group?: string,
) {
  const membership = await access(owner, workspace);
  if (!membership) return;
  if (membership.hasPro) return { kind: 'pro' } as const;
  const usage = membership.freeUsage?.aiCapturesThisWeek;
  if (!usage) return;
  if (usage.used >= usage.limit) return { kind: 'exhausted' } as const;
  const id = group ?? crypto.randomUUID();
  return {
    kind: 'free',
    consume: () =>
      consumeFreeUse(
        env,
        owner,
        workspace.settings.timeZone,
        'ai_capture',
        id,
        fetch,
        membership.sandbox ? 'Sandbox' : 'Production',
      ),
  } as const;
}

export async function allowSmartSuggestions(
  owner: string,
  workspace?: Workspace,
) {
  const current = workspace ?? (await readWorkspace(owner)).workspace;
  return (await access(owner, current))?.features.smartSuggestions ?? true;
}
