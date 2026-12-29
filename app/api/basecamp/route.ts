// Created by Cory McCabe
import { requireOwner, jsonBody, fail } from '@/lib/http';
import { basecampResponse } from '@/lib/basecamp';

export async function POST(request: Request) {
  try {
    return await basecampResponse(
      await requireOwner(request, true),
      await jsonBody(request),
      true,
    );
  } catch (error) {
    return fail(error);
  }
}
