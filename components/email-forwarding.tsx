// Created by Cory McCabe
'use client';
import { useEffect, useState } from 'react';
import { Check, Copy, Mail } from 'lucide-react';
import { Input } from '@/components/ui/input';
import { Button } from '@/components/ui/button';
import { useCurrentAccess } from '@/components/membership-settings';
import type { Membership } from '@/lib/membership';

type Setup = {
  address: string;
  allowedSenders: string[];
  verified: string[];
  maxSenders: number;
  active: boolean;
  connected: boolean;
};

async function load(
  body?: Record<string, string>,
  signal?: AbortSignal,
): Promise<Setup> {
  const response = await fetch('/api/email/forwarding', {
    cache: 'no-store',
    signal,
    ...(body && {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    }),
  });
  const data = (await response.json()) as Setup & { error?: string };
  if (!response.ok)
    throw new Error(data.error || 'Check your connection and try again.');
  return data;
}

export function EmailForwarding({
  membership,
}: {
  membership?: Membership | null;
}) {
  const { access } = useCurrentAccess(membership);
  const [setup, setSetup] = useState<Setup>();
  const [sender, setSender] = useState('');
  const [code, setCode] = useState('');
  const [pending, setPending] = useState('');
  const [message, setMessage] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    const controller = new AbortController();
    load(undefined, controller.signal)
      .then((response) => {
        if (!controller.signal.aborted) {
          setSetup(response);
          setError('');
        }
      })
      .catch(() => {
        if (!controller.signal.aborted)
          setError('We couldn’t check forwarding. Try again.');
      });
    return () => controller.abort();
  }, [reload, access?.status]);

  async function update(action: string, address: string) {
    if (busy) return;
    setBusy(true);
    setError('');
    setMessage('');
    try {
      const data = await load({
        action,
        sender: address,
        ...(action === 'verify' && { code }),
      });
      setSetup(data);
      setCode('');
      setPending(action === 'send-code' ? address : '');
      if (action !== 'send-code') setSender('');
      setMessage(
        action === 'send-code'
          ? 'Code sent. It expires in 10 minutes.'
          : action === 'remove'
            ? 'Sender removed.'
            : 'Sender approved.',
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Try again.');
    } finally {
      setBusy(false);
    }
  }

  const active =
    setup?.active &&
    access !== null &&
    access?.features.emailForwarding !== false;
  return (
    <section
      className="settings-card forwarding-card min-w-0"
      aria-labelledby="forwarding-title"
    >
      <h2 id="forwarding-title" className="flex items-center gap-2 text-xl font-semibold">
        <Mail size={21} aria-hidden="true" />
        Email forwarding
      </h2>
      {!setup && !error && <p>Checking forwarding…</p>}
      {setup && (
        <div className="mt-4 grid min-w-0 gap-5">
          {access === null ? (
            <p>Refresh to check your plan before forwarding email.</p>
          ) : !active ? (
            <p>
              {setup.connected
                ? 'Forwarding is paused. Your setup is saved. Messages sent while paused won’t become tasks, even after you upgrade.'
                : 'Forwarding is included with Pro and the 30-day trial. Open the app and capture your first task to start an eligible trial.'}
            </p>
          ) : (
            <p>
              {setup.allowedSenders.length
                ? 'Forward from an approved sender. That email address tells Followthrough which account gets the tasks.'
                : 'Choose the email you’ll forward from. Each sender can belong to one Followthrough account.'}
            </p>
          )}
          {setup.address && (active || setup.connected) && (
            <div className="grid min-w-0 justify-items-start gap-3 rounded-xl bg-muted p-4">
              <span className="text-sm font-semibold">Forwarding address</span>
              <code className="select-all break-all text-sm">
                {setup.address}
              </code>
              <Button
                type="button"
                variant="outline"
                className="copy-address"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(setup.address);
                    setError('');
                    setMessage('Address copied.');
                  } catch {
                    setError('Select the address above to copy it.');
                  }
                }}
              >
                <Copy size={16} />
                Copy address
              </Button>
            </div>
          )}
          {setup.allowedSenders.length > 0 && (
            <div className="grid gap-2">
              <h3 className="font-semibold">Approved senders</h3>
              {setup.allowedSenders.map((item) => (
                <div
                  key={item}
                  className="flex flex-wrap items-center justify-between gap-2"
                >
                  <span className="break-all">{item}</span>
                  <Button
                    type="button"
                    variant="ghost"
                    size="sm"
                    disabled={busy}
                    className="remove-sender"
                    aria-label={'Remove ' + item}
                    onClick={() => {
                      if (
                        window.confirm(
                          'Stop accepting email from ' + item + '?',
                        )
                      )
                        void update('remove', item);
                    }}
                  >
                    Remove
                  </Button>
                </div>
              ))}
            </div>
          )}
          {active && setup.allowedSenders.length < setup.maxSenders && (
            <fieldset
              disabled={busy}
              className="grid min-w-0 justify-items-start gap-3"
            >
              {!pending ? (
                <>
                  {setup.verified.map((address) => (
                    <Button
                      key={address}
                      type="button"
                      onClick={() => update('enable', address)}
                      className="h-auto max-w-full whitespace-normal break-all py-2"
                    >
                      <Check size={16} />
                      Use {address}
                    </Button>
                  ))}
                  <form
                    className="grid w-full gap-2"
                    onSubmit={(e) => {
                      e.preventDefault();
                      void update('send-code', sender.trim());
                    }}
                  >
                    <label
                      className="font-semibold"
                      htmlFor="forwarding-sender"
                    >
                      {setup.verified.length
                        ? 'Use another email'
                        : 'Add a sender'}
                    </label>
                    <Input
                      id="forwarding-sender"
                      type="email"
                      autoComplete="email"
                      required
                      value={sender}
                      onChange={(e) => setSender(e.target.value)}
                      placeholder="you@example.com"
                    />
                    <Button
                      className="justify-self-start"
                      type="submit"
                      variant={setup.verified.length ? 'outline' : 'default'}
                      disabled={!sender.trim()}
                    >
                      Send verification code
                    </Button>
                  </form>
                </>
              ) : (
                <form
                  className="grid w-full gap-2"
                  onSubmit={(e) => {
                    e.preventDefault();
                    void update('verify', pending);
                  }}
                >
                  <label htmlFor="forwarding-code" className="break-words">
                    Enter the six-digit code sent to {pending}
                  </label>
                  <Input
                    id="forwarding-code"
                    inputMode="numeric"
                    autoComplete="one-time-code"
                    maxLength={6}
                    pattern="[0-9]{6}"
                    required
                    value={code}
                    onChange={(e) => setCode(e.target.value)}
                  />
                  <div className="flex flex-wrap gap-2">
                    <Button type="submit" disabled={code.length !== 6}>
                      Verify sender
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => update('send-code', pending)}
                    >
                      Resend code
                    </Button>
                    <Button
                      type="button"
                      variant="ghost"
                      onClick={() => {
                        setPending('');
                        setError('');
                        setMessage('');
                        setCode('');
                      }}
                    >
                      Change email
                    </Button>
                  </div>
                </form>
              )}
            </fieldset>
          )}
        </div>
      )}
      {error && (
        <p role="alert" className="mt-3 text-destructive">
          {error}
        </p>
      )}
      {error && !setup && (
        <Button
          type="button"
          variant="outline"
          onClick={() => setReload((i) => i + 1)}
        >
          Try again
        </Button>
      )}
      <output className="mt-2 block text-sm">
        {busy ? 'Updating…' : message}
      </output>
    </section>
  );
}
