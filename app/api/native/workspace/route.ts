// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
import { env } from 'cloudflare:workers';
import { requireOwner, jsonBody, fail } from '@/lib/http';
import { mutate, snapshot } from '@/lib/store';
import { integer, object } from '@/lib/validation';

export const dynamic = 'force-dynamic';
const headers = { 'Cache-Control': 'no-store' };

export const GET = nativeStoreRoute(handleGET);

async function handleGET(request: Request) {
  try {
    const state = await snapshot(await requireOwner(request));
    return Response.json({ ...state, supportsChangeWait: true }, { headers });
  } catch (e) {
    return fail(e);
  }
}

// The native relay accepts JSON at this path. A bounded long poll lets an open
// app wait for a change without planning or transferring an unchanged workspace.
async function waitForChange(
  owner: string,
  revision: number,
  signal: AbortSignal,
) {
  const query = env.DB.prepare(
    'SELECT revision FROM workspaces WHERE owner_id = ?',
  ).bind(owner);
  const deadline = Date.now() + 15_000;
  for (let attempt = 0; attempt <= 15 && !signal.aborted; attempt++) {
    const row = await query.first<{ revision: number }>();
    const current = row?.revision ?? 0;
    if (current !== revision) return current;
    const remaining = deadline - Date.now();
    if (remaining <= 0 || attempt === 15 || signal.aborted) break;
    await new Promise((resolve) =>
      setTimeout(resolve, Math.min(1000, remaining)),
    );
  }
  return revision;
}

export const POST = nativeStoreRoute(handlePOST);

async function handlePOST(request: Request) {
  try {
    const owner = await requireOwner(request, true);
    const body = object(await jsonBody(request));
    if (body.action === 'wait_for_change') {
      const since = integer(
        body.revision,
        'Revision',
        0,
        Number.MAX_SAFE_INTEGER,
      );
      const revision = await waitForChange(owner, since, request.signal);
      return Response.json({ revision }, { headers });
    }
    const { state, result } = await mutate(owner, body);
    return Response.json(
      { state: { ...state, supportsChangeWait: true }, result },
      { headers },
    );
  } catch (e) {
    return fail(e);
  }
}
