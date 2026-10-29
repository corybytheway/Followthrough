// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  addressFromHeader,
  authenticateEmailCapture,
  emailTaskSource,
  resendEmailEvent,
  retrieveResendEmail,
} from '@/lib/email-capture';
import { findEmailConnection } from '@/lib/email-connection';
import { fail } from '@/lib/http';
import { saveNaturalLanguageCapture } from '@/lib/save-capture';
import { tokenHash } from '@/lib/shortcut-capture';

export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  try {
    const payload = await request.text();
    if (payload.length > 100_000)
      throw new Error('Email webhook is too large.');
    const event = resendEmailEvent(JSON.parse(payload));
    if (!event) return Response.json({ ok: true, ignored: true });
    const config = await findEmailConnection(event.to);
    if (!config) return Response.json({ ok: true, ignored: true });
    await authenticateEmailCapture(
      request,
      payload,
      config,
      env as unknown as Record<string, string>,
    );
    if (!config.allowedSenders.includes(addressFromHeader(event.from)))
      return Response.json({ ok: true, ignored: true });

    const email = await retrieveResendEmail(event.emailId, config.apiKey);
    const source = emailTaskSource(email);
    const captureGroupId =
      'capture_' + (await tokenHash(`resend:${event.emailId}`));
    const { tasks, duplicate } = await saveNaturalLanguageCapture(
      config.ownerId,
      source,
      captureGroupId,
      { email },
    );
    return Response.json({
      ok: true,
      duplicate,
      taskIds: tasks.map((task) => task.id),
    });
  } catch (error) {
    return fail(error);
  }
}
