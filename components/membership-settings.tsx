// Created by Cory McCabe
'use client';
import { useEffect, useState } from 'react';
import { CircleUserRound } from 'lucide-react';
import type { Membership } from '@/lib/membership';

type Access = Membership | null | undefined;

export function accessDeadline(access: Access) {
  const date =
    access?.status === 'trial' ? access.trialEndsAt : access?.paidThrough;
  return date ? Date.parse(date) : null;
}

// Never present a stale extension of a trial as active, or an unavailable
// account as Free. The workspace refresh resolves the transition.
export function useCurrentAccess(access: Access) {
  const end = accessDeadline(access);
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!end) return;
    const tick = () => setNow(Date.now());
    const timer = window.setInterval(tick, 60_000);
    const boundary =
      end > Date.now() && end - Date.now() < 2_147_483_647
        ? window.setTimeout(tick, end - Date.now() + 10)
        : undefined;
    document.addEventListener('visibilitychange', tick);
    return () => {
      clearInterval(timer);
      clearTimeout(boundary);
      document.removeEventListener('visibilitychange', tick);
    };
  }, [end]);
  return { access: end && end <= now ? null : access, now };
}

export function MembershipSettings({
  membership,
  forwarding,
}: {
  membership: Access;
  forwarding: boolean;
}) {
  const { access, now } = useCurrentAccess(membership);
  if (access === undefined) return null;
  const end = accessDeadline(access);
  const trial = access?.status === 'trial';
  const free = access?.status === 'free';
  const usage = access?.freeUsage;
  const days = end ? Math.ceil((end - now) / 86_400_000) : 0;
  const title = !access
    ? 'Checking your membership'
    : trial
      ? days <= 1
        ? 'Final day of Pro'
        : days + ' days of Pro left'
      : free
        ? 'Free plan'
        : access.status === 'eligible'
          ? '30 days of Pro available'
          : access.plan === 'lifetime'
            ? 'Lifetime Pro'
            : access.plan === 'annual'
              ? 'Annual Pro'
              : 'Monthly Pro';
  return (
    <section className="settings-card membership-card" aria-label="Membership">
      <h2 className="flex items-center gap-2 text-xl font-semibold">
        <CircleUserRound size={21} aria-hidden="true" />
        Membership
      </h2>
      {access?.sandbox && <p>App Store sandbox · Test purchases only</p>}
      <strong className="status-label">{title}</strong>
      {!access && (
        <p>
          We couldn’t verify your plan. Your tasks and settings are safe.
          Refresh to check again.
        </p>
      )}
      {access?.status === 'eligible' && (
        <p>Your first saved task starts a 30-day trial.</p>
      )}
      {access?.hasPro && (
        <p>Unlimited AI task captures and Do This For Me handoffs.</p>
      )}
      {end && (
        <p>
          {trial ? 'Trial ends' : 'Access through'}{' '}
          {new Date(end).toLocaleString(undefined, {
            dateStyle: 'medium',
            timeStyle: 'short',
          })}
          .
          {access?.status === 'grace' &&
            ' Check your App Store payment method to keep Pro.'}
        </p>
      )}
      {free && (
        <p>
          {access?.trialEndsAt && 'Your Pro trial ended. '}Your tasks, projects,
          settings and calendars are still here.
        </p>
      )}
      {usage && (
        <p>
          AI captures this week{' '}
          <strong>
            {usage.aiCapturesThisWeek.used} of {usage.aiCapturesThisWeek.limit}
          </strong>
          <small>
            {usage.aiCapturesThisWeek.used >= usage.aiCapturesThisWeek.limit
              ? 'Basic capture stays available. AI resets Monday.'
              : 'Resets Monday. One prompt can create several tasks.'}
          </small>
          <span className="mt-3 inline-block">Do This For Me</span>{' '}
          <strong>
            {usage.handoffsToday.used} of {usage.handoffsToday.limit}
          </strong>
          <small>
            One task per day. Retrying the same task doesn’t count twice.
          </small>
        </p>
      )}
      {trial && <p>Basic capture and planning stay free.</p>}
      {(trial || free) && (
        <>
          {forwarding && (
            <p>
              Your settings are saved. Emails forwarded on Free won’t become
              tasks.
            </p>
          )}
          <p>
            On Free, the iPhone Lock Screen widget opens Today and Control
            Center opens standard capture. You can leave both in place.
          </p>
        </>
      )}
    </section>
  );
}
