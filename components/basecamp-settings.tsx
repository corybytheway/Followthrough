// Created by Cory McCabe
'use client';
import { useEffect, useState } from 'react';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { CheckCircle2, Copy } from 'lucide-react';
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
  const data = await response.json() as Info & {error?: string; authorizeUrl:string};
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
    <div className="mt-6 grid gap-5 text-base leading-relaxed">
      {error && (
        <p className="form-error" role="alert">
          {error}
        </p>
      )}
      {!info && !error && <p>Checking your connection…</p>}
      {info?.connected ? (
        <>
          <p className="flex items-center gap-2 font-semibold">
            <CheckCircle2 size={20} />
            Basecamp connected
          </p>
          {info.iosTriage && (
            <>
              {info.destination ? (
                <div className="rounded-xl border p-4">
                  <p className="text-sm text-muted-foreground">
                    New cards go to
                  </p>
                  <p className="font-semibold">
                    {info.destination.name} · {info.destination.column}
                  </p>
                </div>
              ) : (
                <p>
                  Check that your account can access the iOS App Card Table and
                  its Triage column.
                </p>
              )}
              <Button
                disabled={busy}
                variant="outline"
                onClick={() => run('verifyBoard')}
              >
                Check board access
              </Button>
            </>
          )}
          <p>
            Open a saved task and choose <strong>Send to Basecamp</strong>. Use{' '}
            <strong>Refresh connection</strong> if the task is already open. You
            can review every card before sharing it.
          </p>
          <a className="font-medium underline" href="/tasks">
            Open tasks
          </a>
          <Button
            variant="ghost"
            disabled={busy}
            onClick={() => {
              if (
                confirm(
                  'Remove the connection and all local card links? Your Basecamp cards will stay intact.',
                )
              )
                void run('disconnect');
            }}
          >
            Disconnect Basecamp
          </Button>
        </>
      ) : (
        info && (
          <>
            {info.iosTriage && (
              <p>
                Send new cards to <strong>iOS App · Triage</strong> or fill in
                missing details on an existing card. Moving a linked card to
                Done completes its task in Followthrough.
              </p>
            )}
            {info.canSetUp && (!info.configured || edit) ? (
              <>
                <div className="grid gap-2">
                  <h2 className="font-semibold">1. Register Followthrough</h2>
                  <p>
                    Open{' '}
                    <a
                      className="underline"
                      rel="noreferrer"
                      target="_blank"
                      href="https://launchpad.37signals.com/integrations"
                    >
                      37signals integrations
                    </a>
                    . Choose Basecamp and use <strong>Followthrough</strong> as
                    the name and{' '}
                    <strong>{new URL(info.callback).origin}</strong> as the
                    website.
                  </p>
                  <span className="mt-1 text-sm font-medium">Redirect URI</span>
                  <div className="flex flex-wrap items-center gap-2 rounded-lg bg-muted p-3">
                    <code className="min-w-0 flex-1 break-all text-sm">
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
                          setError('Select and copy the redirect URI above.');
                        }
                      }}
                    >
                      <Copy />
                      {copied ? 'Copied' : 'Copy'}
                    </Button>
                  </div>
                </div>
                <form
                  className="grid gap-4 border-t pt-5"
                  method="post"
                  autoComplete="off"
                  onSubmit={(e) => {
                    e.preventDefault();
                    const form = e.currentTarget;
                    const clientId = (
                      form.elements.namedItem(
                        'basecamp-client',
                      ) as HTMLInputElement
                    ).value.trim();
                    const clientSecret = (
                      form.elements.namedItem(
                        'basecamp-secret',
                      ) as HTMLInputElement
                    ).value.trim();
                    form.reset();
                    void run('register', { clientId, clientSecret });
                  }}
                >
                  <h2 className="font-semibold">2. Connect your account</h2>
                  <p>
                    Enter the two values from 37signals here. They are encrypted
                    for your workspace. You’ll approve access on Basecamp next.
                  </p>
                  <label className="grid gap-1.5 text-sm font-medium">
                    Client ID
                    <Input
                      id="basecamp-client"
                      required
                      autoComplete="off"
                      spellCheck={false}
                      autoCapitalize="off"
                    />
                  </label>
                  <label className="grid gap-1.5 text-sm font-medium">
                    Client secret
                    <Input
                      type="password"
                      id="basecamp-secret"
                      required
                      autoComplete="off"
                    />
                  </label>
                  <Button type="submit" disabled={busy}>
                    Connect Basecamp
                  </Button>
                </form>
              </>
            ) : info.configured ? (
              <>
                <Button disabled={busy} onClick={() => run('connect')}>
                  Connect Basecamp
                </Button>
                {info.canSetUp && (
                  <Button
                    disabled={busy}
                    variant="ghost"
                    onClick={() => setEdit(true)}
                  >
                    Change registration
                  </Button>
                )}
              </>
            ) : (
              <p>
                Basecamp setup is currently available to the workspace owner.
              </p>
            )}
          </>
        )
      )}
      {busy && <p role="status">Checking Basecamp…</p>}
    </div>
  );
}
