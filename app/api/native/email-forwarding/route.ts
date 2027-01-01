// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
import { fail, jsonBody, requireOwner } from '@/lib/http';
import { forwardingSettings } from '@/lib/email-forwarding';
import { object } from '@/lib/validation';

const headers = { 'Cache-Control': 'private, no-store' };
export const GET = nativeStoreRoute(handleGET);

async function handleGET(request: Request) {
  try {
    return Response.json(
      await forwardingSettings(await requireOwner(request)),
      { headers },
    );
  } catch (error) {
    return fail(error);
  }
}

export const POST = nativeStoreRoute(handlePOST);

async function handlePOST(request: Request) {
  try {
    const owner = await requireOwner(request, true);
    return Response.json(
      await forwardingSettings(owner, object(await jsonBody(request))),
      { headers },
    );
  } catch (error) {
    return fail(error);
  }
}
