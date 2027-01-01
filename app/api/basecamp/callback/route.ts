// Created by Cory McCabe
import { requireOwner } from '@/lib/http';
import { finishBasecamp } from '@/lib/basecamp-store';
import { InputError } from '@/lib/validation';

export const dynamic = 'force-dynamic';
export async function GET(request: Request) {
  const headers = {
    'Cache-Control': 'no-store',
    'Referrer-Policy': 'no-referrer',
    'X-Robots-Tag': 'noindex, nofollow',
    'Content-Type': 'text/plain; charset=utf-8',
  };
  try {
    const owner = await requireOwner(request);
    await finishBasecamp(owner, new URL(request.url).searchParams);
    return new Response(null, {
      status: 303,
      headers: { ...headers, Location: '/settings/basecamp' },
    });
  } catch (error) {
    return new Response(
      error instanceof InputError
        ? error.message
        : 'Could not connect Basecamp. Start again in Followthrough.',
      { headers, status: 400 },
    );
  }
}
