// Created by Cory McCabe
import {
  configureEmailProvider,
  emailCaptureStatus,
} from '@/lib/email-connection';
import { fail, jsonBody, requireOwner } from '@/lib/http';
import { InputError, object, text } from '@/lib/validation';
import { calendarConfig } from '@/lib/calendar-store';

export const dynamic = 'force-dynamic';
const headers = { 'Cache-Control': 'no-store' };

export async function GET(request: Request) {
  try {
    return Response.json(
      await emailCaptureStatus(await requireOwner(request)),
      { headers },
    );
  } catch (error) {
    return fail(error);
  }
}

export async function POST(request: Request) {
  try {
    const ownerId = await requireOwner(request, true);
    if (ownerId !== calendarConfig().CALENDAR_BACKGROUND_OWNER_ID)
      throw Object.assign(new InputError('Provider access denied.'), {
        status: 403,
      });
    const body = object(await jsonBody(request));
    if (
      body.action !== 'configure-provider' ||
      'allowedSenders' in body ||
      'address' in body
    )
      throw Object.assign(
        new InputError('Use Email forwarding to manage verified senders.'),
        { status: 403 },
      );
    const result = await configureEmailProvider(ownerId, {
      apiKey: text(body.apiKey, 'Resend API key', 1000, true),
      webhookSecret: text(
        body.webhookSecret,
        'Webhook signing secret',
        1000,
        true,
      ),
    });
    return Response.json(result, { headers });
  } catch (error) {
    return fail(error);
  }
}
