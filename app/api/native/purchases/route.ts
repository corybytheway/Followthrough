// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import { requireOwner, jsonBody, fail } from '@/lib/http';
import { object } from '@/lib/validation';
import { purchaseRequest } from '@/lib/apple-purchases';

export async function POST(request: Request) {
  try {
    const owner = await requireOwner(request, true);
    const reply = await purchaseRequest(
      env,
      owner,
      object(await jsonBody(request)),
    );
    return Response.json(reply, { headers: { 'Cache-Control': 'no-store' } });
  } catch (error) {
    return fail(error);
  }
}
