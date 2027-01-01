// Created by Cory McCabe
'use client';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { ArrowUpRight, CheckCircle2, Copy } from 'lucide-react';
import type { PreferredBoard } from '@/lib/basecamp-api';

type Info = {
  connected: boolean;
  configured: boolean;
  canSetUp: boolean;
  iosTriage: boolean;
  callback: string;
  destination?: PreferredBoard;
};
async function request(action: string, fields: Record<string, string> = {}) {
  const response = await fetch('/api/basecamp', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ action, ...fields }),
    cache: 'no-store',
  });
  const data = (await response.json()) as Info & {
    error?: string;
    authorizeUrl: string;
  };
  if (!response.ok) throw new Error(data.error || 'Could not reach Basecamp.');
  return data;
}

export function BasecampSettings() {
  const [info, setInfo] = useState<Info>();
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const [edit, setEdit] = useState(false);
  const [error, setError] = useState('');
  useEffect(() => {
    let current = true;
    request('connection')
      .then((data) => {
        if (current) setInfo(data);
      })
      .catch((e) => {
        if (current) setError(e.message);
      });
    return () => {
      current = false;
    };
  }, []);
  async function run(action: string, fields?: Record<string, string>) {
    if (busy) return;
    setBusy(true);
    setError('');
    try {
      const result = await request(action, fields);
      if (action === 'verifyBoard')
        setInfo((prev) => prev && { ...prev, destination: result.destination });
      else if (action === 'disconnect') setInfo(await request('connection'));
      else {
        const url = new URL(result.authorizeUrl);
        if (url.origin !== 'https://launchpad.37signals.com')
          throw new Error('Could not start Basecamp sign-in.');
        window.location.assign(url.href);
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Please try again.');
      if (action === 'verifyBoard')
        setInfo((prev) => prev && { ...prev, destination: undefined });
    } finally {
      setBusy(false);
    }
  }
  return (
    <div className="mt-6 grid min-w-0 gap-5 text-sm">
      {error && (
        <p className="form-error" role="alert">
          {error}
        </p>
      )}
      {!info && !error && <output>Checking connection…</output>}
      {info?.connected ? (
        <>
          <div className="grid gap-3 rounded-xl bg-muted p-4">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="flex items-center gap-2 font-medium">
                <CheckCircle2 className="size-4" /> Connected
              </div>
              <button
                type="button"
                className="basecamp-link"
                disabled={busy}
                onClick={() => run('connect')}
              >
                Reconnect Basecamp
              </button>
            </div>
            {info.destination && (
              <div>
                <p className="text-xs text-muted-foreground">New cards go to</p>
                <p className="mt-1 font-medium">
                  {info.destination.name} · {info.destination.column}
                </p>
              </div>
            )}
            {info.iosTriage && (
              <Button
                disabled={busy}
                variant="outline"
                onClick={() => run('verifyBoard')}
              >
                Check board access
              </Button>
            )}
          </div>
          <div className="flex flex-wrap items-center justify-between gap-2">
            <Link className="basecamp-link" href="/tasks">
              Open tasks <ArrowUpRight className="inline size-4" />
            </Link>
            <Button
              variant="ghost"
              disabled={busy}
              onClick={() => {
                if (
                  confirm(
                    'Disconnect Basecamp and remove all task links? Your cards will stay in Basecamp.',
                  )
                )
                  void run('disconnect');
              }}
            >
              Disconnect Basecamp
            </Button>
          </div>
        </>
      ) : (
        info &&
        (info.canSetUp && (!info.configured || edit) ? (
          <>
            <div className="grid min-w-0 gap-3">
              <p className="leading-relaxed">
                Register <strong>Followthrough</strong> for Basecamp in{' '}
                <a
                  className="basecamp-link"
                  rel="noreferrer"
                  target="_blank"
                  href="https://launchpad.37signals.com/integrations"
                >
                  37signals integrations
                </a>
                . Use <strong>{new URL(info.callback).origin}</strong> as the
                website.
              </p>
              <div className="grid min-w-0 gap-1.5">
                <span className="font-medium">Redirect URI</span>
                <div className="flex flex-wrap items-center gap-2 rounded-lg bg-muted p-2.5">
                  <code className="min-w-0 flex-1 [overflow-wrap:anywhere] text-xs">
                    {info.callback}
                  </code>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={async () => {
                      try {
                        await navigator.clipboard.writeText(info.callback);
                        setCopied(true);
                      } catch {
                        setError('Select and copy the redirect URI.');
                      }
                    }}
                  >
                    <Copy />
                    {copied ? 'Copied' : 'Copy'}
                  </Button>
                </div>
              </div>
            </div>
            <form
              className="grid min-w-0 gap-4"
              method="post"
              autoComplete="off"
              onSubmit={(e) => {
                e.preventDefault();
                const form = e.currentTarget;
                const clientId = (
                  form.elements.namedItem('basecamp-client') as HTMLInputElement
                ).value.trim();
                const clientSecret = (
                  form.elements.namedItem('basecamp-secret') as HTMLInputElement
                ).value.trim();
                form.reset();
                void run('register', { clientId, clientSecret });
              }}
            >
              <label
                htmlFor="basecamp-client"
                className="grid gap-1.5 font-medium"
              >
                Client ID
                <Input
                  id="basecamp-client"
                  required
                  autoComplete="off"
                  spellCheck={false}
                  autoCapitalize="off"
                />
              </label>
              <label
                htmlFor="basecamp-secret"
                className="grid gap-1.5 font-medium"
              >
                Client secret
                <Input
                  type="password"
                  id="basecamp-secret"
                  required
                  autoComplete="off"
                />
              </label>
              <Button className="basecamp-action" type="submit" disabled={busy}>
                Connect Basecamp
              </Button>
              {edit && (
                <Button
                  type="button"
                  variant="ghost"
                  disabled={busy}
                  onClick={() => setEdit(false)}
                >
                  Cancel
                </Button>
              )}
            </form>
          </>
        ) : info.configured ? (
          <>
            <p>
              {info.iosTriage ? (
                <>
                  Create cards in <strong>iOS App · Triage</strong> from your
                  tasks.
                </>
              ) : (
                'Create cards from your Followthrough tasks.'
              )}
            </p>
            <Button
              className="basecamp-action"
              disabled={busy}
              onClick={() => run('connect')}
            >
              Connect Basecamp
            </Button>
            {info.canSetUp && (
              <button
                type="button"
                className="basecamp-link justify-self-center"
                disabled={busy}
                onClick={() => setEdit(true)}
              >
                Change registration
              </button>
            )}
          </>
        ) : (
          <p>Your workspace owner can set up Basecamp.</p>
        ))
      )}
      {busy && <output>Checking Basecamp…</output>}
    </div>
  );
}
