// Created by Cory McCabe
import { requireOwner, jsonBody, fail } from '@/lib/http';
import { object } from '@/lib/validation';
import {
  requireSuggestions,
  refreshWorkspaceSuggestions,
  suggestionAction,
  suggestionResponse,
} from '@/lib/suggestion-store';
export const dynamic = 'force-dynamic';
const headers = { 'Cache-Control': 'no-store' };
export async function GET(request: Request) {
  try {
    return Response.json(
      await suggestionResponse(await requireOwner(request)),
      { headers },
    );
  } catch (error) {
    return fail(error);
  }
}
export async function POST(request: Request) {
  try {
    const owner = await requireOwner(request, true),
      input = object(await jsonBody(request));
    requireSuggestions(owner);
    if (['connect_gmail', 'preview_gmail_task', 'queue_gmail_followups', 'replay_gmail_task'].includes(String(input.action)))
      return Response.json({ error: 'Inbox review has been retired. You can still forward email to Followthrough.' }, { status: 410, headers });
    if (input.action === 'refresh') {
      await refreshWorkspaceSuggestions(owner);
      return Response.json(await suggestionResponse(owner), { headers });
    }
    return Response.json(await suggestionAction(owner, input), { headers });
  } catch (error) {
    return fail(error);
  }
}
