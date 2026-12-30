// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import {
  addressFromHeader,
  authenticateEmailCapture,
  emailTaskSource,
  emailProjectContext,
  resendEmailEvent,
  retrieveResendEmail,
} from '@/lib/email-capture';
import { findEmailConnection, sharedInbox } from '@/lib/email-connection';
import { confirmEmailCapture } from '@/lib/email-confirmation';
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
    const recipient = await findEmailConnection(event.to);
    if (!recipient) {
      console.info('Email capture ignored', {
        emailId: event.emailId,
        reason: 'unknown_recipient',
      });
      return Response.json({
        ok: true,
        ignored: true,
        reason: 'unknown_recipient',
      });
    }
    await authenticateEmailCapture(
      request,
      payload,
      recipient,
      env as unknown as Record<string, string>,
    );
    const sender = addressFromHeader(event.from);
    const config =
      'resolveSender' in recipient
        ? await recipient.resolveSender(sender)
        : recipient;
    if (!config || !config.allowedSenders.includes(sender)) {
      console.info('Email capture ignored', {
        emailId: event.emailId,
        reason: 'sender_not_allowed',
      });
      return Response.json({
        ok: true,
        ignored: true,
        reason: 'sender_not_allowed',
      });
    }

    // Verify the webhook and sender first. Never download, parse, forward or
    // queue the content of messages delivered while forwarding is paused.
    if (
      config.managed ||
      env.FT_MEMBERSHIP_ENABLED === 'true' ||
      env.FT_TESTFLIGHT_MEMBERSHIPS === 'true'
    ) {
      const { allowForwarding } = await import('@/lib/membership-policy');
      if (!(await allowForwarding(config.ownerId, config.managed))) {
        return Response.json({
          ok: true,
          ignored: true,
          reason: 'forwarding_paused',
        });
      }
    }

    const email = await retrieveResendEmail(event.emailId, config.apiKey);
    if (config.managed) {
      const visible = [...email.to, ...email.cc].map(addressFromHeader);
      const headerRecipients = [email.headers.to, email.headers.cc]
        .filter(Boolean)
        .flatMap((line) => line.split(',').map(addressFromHeader));
      // On a shared mailbox a redirect or Bcc can retain the third party's
      // original From. Never route it to that person's account.
      const explicitlyAddressed = config.visibleRecipient
        ? visible.includes(config.visibleRecipient) &&
          (!headerRecipients.length ||
            headerRecipients.includes(config.visibleRecipient))
        : email.deliveredTo.includes(config.address);
      if (
        !explicitlyAddressed ||
        !email.authenticated ||
        addressFromHeader(email.from) !== sender ||
        !email.headers.from ||
        // Reject multiple From mailboxes instead of selecting the last one.
        /[<>@].*</.test(
          email.headers.from.replace(/^"(?:[^"\\]|\\.)*"\s*/, ''),
        ) ||
        addressFromHeader(email.headers.from) !== sender ||
        // An old retry must not migrate to a later owner of the sender.
        (config.approvedAt &&
          (email.receivedAt === null || email.receivedAt < config.approvedAt))
      )
        return Response.json({
          ok: true,
          ignored: true,
          reason: 'sender_not_verified',
        });
      if (
        email.headers['auto-submitted'] &&
        email.headers['auto-submitted'].toLowerCase() !== 'no'
      )
        return Response.json({
          ok: true,
          ignored: true,
          reason: 'automated_reply',
        });
    }
    if (email.headers['x-followthrough-capture-confirmation'])
      return Response.json({
        ok: true,
        ignored: true,
        reason: 'confirmation_email',
      });
    const source = emailTaskSource(email);
    const captureGroupId =
      'capture_' + (await tokenHash(`resend:${event.emailId}`));
    const { tasks, duplicate, projects, updatedTaskIds } =
      await saveNaturalLanguageCapture(config.ownerId, source, captureGroupId, {
        email: emailProjectContext(email, config.address),
      });
    let confirmation: string;
    try {
      confirmation = await confirmEmailCapture(
        {
          ownerId: config.ownerId,
          emailId: event.emailId,
          address: config.managed ? sharedInbox : config.address,
          sender: event.from,
          subject: email.subject,
          tasks,
          projects,
          headers: email.headers,
          messageId: email.messageId,
          updatedTaskIds,
        },
        config.apiKey,
      );
    } catch (error) {
      console.error('Email tasks saved; confirmation pending', {
        emailId: event.emailId,
        error: error instanceof Error ? error.message : 'Unknown error',
      });
      // A non-2xx response lets Resend retry the receipt. Capture IDs keep the
      // already-saved tasks from being created again on the next attempt.
      return Response.json(
        {
          ok: false,
          tasksCreated: tasks.length > (updatedTaskIds?.length || 0),
          tasksUpdated: Boolean(updatedTaskIds?.length),
          duplicate,
          taskIds: tasks.map((task) => task.id),
          confirmation: 'pending',
        },
        { status: 503 },
      );
    }
    console.info('Email capture completed', {
      emailId: event.emailId,
      taskCount: tasks.length,
      duplicate,
      confirmation,
    });
    return Response.json({
      ok: true,
      duplicate,
      confirmation,
      taskIds: tasks.map((task) => task.id),
      updatedTaskIds,
    });
  } catch (error) {
    return fail(error);
  }
}
