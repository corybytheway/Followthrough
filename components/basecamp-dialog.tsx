// Created by Cory McCabe
'use client';

import { useEffect, useEffectEvent, useRef, useState } from 'react';
import {
  ArrowUpRight,
  CalendarDays,
  CheckSquare,
  Columns3,
  Loader2,
  Square,
} from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog';
import type { Account, Board } from '@/lib/basecamp-api';
import type { planCard } from '@/lib/basecamp-send';
import type { Task } from '@/lib/model';

type Preview = Awaited<ReturnType<typeof planCard>>['preview'];
type Status = {
  configured: boolean;
  canSetUp?: boolean;
  iosTriage?: boolean;
  accounts: Account[];
  defaultAccount?: string;
  defaultBoard?: string;
  link: null | {
    phase: 'creating' | 'sending' | 'linked' | 'finished';
    url: string | null;
    problem?: string;
  };
};
type Reply = Status & {
  boards: Board[];
  preview: Preview;
  authorizeUrl: string;
};

function Review({ preview: p }: { preview: Preview }) {
  return (
    <section className="grid gap-3 rounded-xl border p-4 text-sm break-words">
      <p className="text-muted-foreground text-xs">
        {[p.account, p.project, p.board, p.column].filter(Boolean).join(' / ')}
      </p>
      <h3 className="font-semibold text-base">{p.title}</h3>
      {p.dueDate && (
        <p className="flex items-center gap-2">
          <CalendarDays size={16} />
          {p.keepsDate ? 'Keeping due date' : 'Due'} {p.dueDate}
        </p>
      )}
      {p.keepsNotes && (
        <p>
          Keeping the card’s existing notes. No new notes or original input will
          be added.
        </p>
      )}
      {p.notes && <p className="whitespace-pre-wrap">{p.notes}</p>}
      {p.source && (
        <div>
          <strong>Original input</strong>
          <p className="whitespace-pre-wrap">{p.source}</p>
        </div>
      )}
      {p.keptSteps > 0 && <p>Keeping {p.keptSteps} existing subtasks.</p>}
      {p.markComplete && <p>Finish checking off “{p.markComplete}”.</p>}
      {p.steps.length > 0 && (
        <div className="grid gap-2">
          <strong>Subtasks to add</strong>
          {p.steps.map((step) => (
            <div key={step.title} className="flex items-start gap-2">
              {step.done ? (
                <CheckSquare
                  className="mt-0.5 size-4 shrink-0"
                  aria-label="Completed"
                />
              ) : (
                <Square className="mt-0.5 size-4 shrink-0" aria-label="Open" />
              )}
              <span className={step.done ? 'line-through' : ''}>
                {step.title}
              </span>
            </div>
          ))}
        </div>
      )}
    </section>
  );
}

export function BasecampButton({
  task,
  disabled,
  refresh,
}: {
  task: Task;
  disabled: boolean;
  refresh: (signal: AbortSignal) => Promise<void>;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <Button
        type="button"
        variant="outline"
        disabled={disabled}
        onClick={() => setOpen(true)}
      >
        <Columns3 /> Send to Basecamp
      </Button>
      {open && (
        <BasecampDialog
          task={task}
          close={() => setOpen(false)}
          refresh={refresh}
        />
      )}
    </>
  );
}

function BasecampDialog({
  task,
  close,
  refresh,
}: {
  task: Task;
  close: () => void;
  refresh: (signal: AbortSignal) => Promise<void>;
}) {
  const [status, setStatus] = useState<Status>();
  const [account, setAccount] = useState('');
  const [boards, setBoards] = useState<Board[]>([]);
  const [board, setBoard] = useState('');
  const [existing, setExisting] = useState(false);
  const [cardUrl, setCardUrl] = useState('');
  const [includeSource, setIncludeSource] = useState(false);
  const [preview, setPreview] = useState<Preview>();
  const [busy, setBusy] = useState(true);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [authorize, setAuthorize] = useState('');
  const current = useRef<AbortController | null>(null);
  const link = status?.link;
  const connected = !!status?.accounts.length;
  const linked = !!link?.url;
  const target = link
    ? { cardUrl: link.url ?? '' }
    : existing
      ? { cardUrl: cardUrl.trim() }
      : { accountId: account, boardId: board };
  const canReview = linked || (existing ? !!cardUrl.trim() : !!board);

  async function call(
    action: string,
    signal: AbortSignal,
    fields: Record<string, unknown> = {},
  ) {
    const response = await fetch('/api/basecamp', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      signal,
      body: JSON.stringify({
        action,
        taskId: task.id,
        expectedUpdatedAt: task.updatedAt,
        ...fields,
      }),
    });
    const data = (await response.json()) as Reply & { error?: string };
    if (signal.aborted) throw new Error('Cancelled');
    if (!response.ok) throw new Error(data.error || 'Couldn’t reach Basecamp.');
    return data;
  }

  async function run(action: string, selected?: string) {
    current.current?.abort();
    const controller = new AbortController();
    current.current = controller;
    const signal = controller.signal;
    setBusy(true);
    setError('');
    setMessage('');
    try {
      if (action === 'connect') {
        // Keep the task open during the separate Launchpad sign-in.
        const tab = window.open('about:blank', '_blank');
        if (tab) tab.opener = null;
        try {
          const result = await call(action, signal);
          if (tab) tab.location.replace(result.authorizeUrl);
          else setAuthorize(result.authorizeUrl);
          setMessage('After connecting, refresh the connection here.');
        } catch (reason) {
          tab?.close();
          throw reason;
        }
        return;
      }
      if (action === 'preview') {
        const result = await call(action, signal, { ...target, includeSource });
        setPreview(result.preview);
        return;
      }
      let state = status;
      if (action !== 'boards') {
        state = await call(action, signal, {
          ...target,
          includeSource,
          fingerprint: preview?.fingerprint,
        });
        setStatus(state);
        setAuthorize('');
        setPreview(undefined);
        if (action === 'send') setIncludeSource(false);
        if (action === 'check' && state.link?.phase === 'finished') {
          await refresh(signal);
        }
        if (action === 'check' && !state.link?.problem)
          setMessage(
            state.link?.phase === 'finished'
              ? 'Completion handled.'
              : 'This card is still open.',
          );
        if (action === 'unlink' || action === 'disconnect') {
          setIncludeSource(false);
          setExisting(false);
          setCardUrl('');
        }
      }
      if (!state?.accounts.length || state.link) return;
      const accountId =
        selected ||
        state.accounts.find((a) => a.id === state.defaultAccount)?.id ||
        state.accounts[0].id;
      setAccount(accountId);
      setBoard('');
      setBoards([]);
      const result = await call('boards', signal, { accountId });
      setBoards(result.boards);
      setBoard(
        result.boards.find(
          (b) =>
            b.id === state.defaultBoard && state?.defaultAccount === accountId,
        )?.id || (result.boards.length === 1 ? result.boards[0].id : ''),
      );
    } catch (reason) {
      if (signal.aborted) return;
      setError(
        reason instanceof Error ? reason.message : 'Couldn’t reach Basecamp.',
      );
      setPreview(undefined);
      if (action === 'send') {
        try {
          setStatus(await call('status', signal));
        } catch {
          /* Preserve the original failure. */
        }
      }
    } finally {
      if (!signal.aborted) setBusy(false);
    }
  }

  const loadStatus = useEffectEvent(() => run('status'));
  useEffect(() => {
    // Avoid starting a request for a dialog already dismissed or remounted.
    let mounted = true;
    queueMicrotask(() => {
      if (mounted) void loadStatus();
    });
    return () => {
      mounted = false;
      current.current?.abort();
    };
  }, [task.id, task.updatedAt]);

  return (
    <Dialog
      open
      onOpenChange={(open) => {
        if (!open && !busy) close();
      }}
    >
      <DialogContent className="max-h-[90dvh] overflow-y-auto sm:max-w-md">
        <DialogHeader>
          <DialogTitle>Send to Basecamp</DialogTitle>
          <DialogDescription>{task.title}</DialogDescription>
        </DialogHeader>
        {error && (
          <p role="alert" className="form-error">
            {error}
          </p>
        )}
        {message && <output className="text-sm">{message}</output>}
        {busy && (
          <output className="flex items-center gap-2 text-sm">
            <Loader2 className="spin size-4" />
            Working with Basecamp…
          </output>
        )}
        {status && !status.configured && (
          <p className="text-sm">
            {status.canSetUp ? (
              <a
                href="/settings/basecamp"
                className="underline"
                target="_blank"
                rel="noreferrer"
              >
                Set up Basecamp
              </a>
            ) : (
              'Basecamp hasn’t been set up on the Followthrough server yet.'
            )}
          </p>
        )}
        {status?.configured && !connected && (
          <p className="text-sm">
            Connect your account to create a card or fill in a card your team
            already started.
          </p>
        )}
        {connected && !preview && !link && (
          <div className="grid gap-4">
            <fieldset
              className="grid grid-cols-2 gap-1 rounded-xl bg-muted p-1"
              aria-label="Destination"
            >
              {['New card', 'Existing card'].map((label, i) => (
                <Button
                  type="button"
                  key={label}
                  aria-pressed={existing === !!i}
                  variant={existing === !!i ? 'outline' : 'ghost'}
                  disabled={busy}
                  onClick={() => {
                    setExisting(!!i);
                    setError('');
                  }}
                >
                  {label}
                </Button>
              ))}
            </fieldset>
            {existing ? (
              <label
                htmlFor="basecamp-card-link"
                className="grid gap-2 text-sm"
              >
                Basecamp card link
                <Input
                  id="basecamp-card-link"
                  type="url"
                  value={cardUrl}
                  placeholder="https://3.basecamp.com/…"
                  disabled={busy}
                  onChange={(e) => setCardUrl(e.target.value)}
                />
                <span className="text-muted-foreground text-xs">
                  Fill empty fields and add missing subtasks. The card stays in
                  its current column.
                </span>
              </label>
            ) : (
              <>
                <label className="grid gap-1 text-sm">
                  Account
                  <select
                    className="min-w-0 rounded-lg border bg-background p-2"
                    disabled={busy}
                    value={account}
                    onChange={(e) => void run('boards', e.target.value)}
                  >
                    {status.accounts.map((item) => (
                      <option key={item.id} value={item.id}>
                        {item.name}
                      </option>
                    ))}
                  </select>
                </label>
                <label className="grid gap-1 text-sm">
                  Project and Card Table
                  <select
                    className="min-w-0 rounded-lg border bg-background p-2"
                    disabled={busy}
                    value={board}
                    onChange={(e) => setBoard(e.target.value)}
                  >
                    <option value="">Choose a Card Table</option>
                    {boards.map((item) => (
                      <option key={item.id} value={item.id}>
                        {item.name}
                      </option>
                    ))}
                  </select>
                </label>
                {!boards.length && !busy && !error && (
                  <p className="text-sm">
                    {status?.iosTriage
                      ? 'No iOS App Card Table found. Check the account and project access.'
                      : 'No enabled Card Tables found for this account.'}
                  </p>
                )}
                {!!boards.length && status?.iosTriage && (
                  <p className="text-sm">New cards go to Triage.</p>
                )}
              </>
            )}
          </div>
        )}
        {connected && link && !preview && (
          <>
            <p className="text-sm">
              {link.phase === 'creating'
                ? 'Basecamp didn’t confirm creation. Check for the card before clearing this link. If it exists, use its link to finish sending.'
                : link.phase === 'sending'
                  ? 'The send was interrupted. Review what’s still missing.'
                  : link.phase === 'finished'
                    ? 'Completion checks have ended for this link.'
                    : 'This task is linked to a Basecamp card.'}
            </p>
            {link.problem && (
              <p role="alert" className="text-sm">
                {link.problem}
              </p>
            )}
            {link.url && (
              <a
                className="flex items-center gap-1 text-sm underline"
                href={link.url}
                target="_blank"
                rel="noreferrer"
              >
                Open in Basecamp <ArrowUpRight size={16} />
              </a>
            )}
            {link.phase === 'linked' && (
              <Button
                type="button"
                disabled={busy}
                variant="outline"
                onClick={() => void run('check')}
              >
                Check completion
              </Button>
            )}
            <Button
              type="button"
              disabled={busy}
              variant="ghost"
              onClick={() => {
                if (
                  window.confirm(
                    'Stop syncing this task? The Basecamp card will stay where it is.',
                  )
                )
                  void run('unlink');
              }}
            >
              Unlink card
            </Button>
          </>
        )}
        {connected &&
          status.configured &&
          (!link || link.phase === 'sending' || link.phase === 'linked') && (
            <>
              {preview ? (
                <Review preview={preview} />
              ) : (
                task.source && (
                  <label className="flex items-center gap-2 text-sm">
                    <input
                      type="checkbox"
                      checked={includeSource}
                      disabled={busy}
                      onChange={(e) => setIncludeSource(e.target.checked)}
                    />{' '}
                    Include original input
                  </label>
                )
              )}
              <p className="text-muted-foreground text-xs">
                When the card moves to Done, Followthrough completes this task.
                Moving it back won’t reopen the task.
              </p>
              {preview && (
                <Button
                  type="button"
                  disabled={busy}
                  variant="outline"
                  onClick={() => setPreview(undefined)}
                >
                  Back
                </Button>
              )}
              <Button
                type="button"
                disabled={busy || !canReview}
                onClick={() => void run(preview ? 'send' : 'preview')}
              >
                {preview
                  ? preview.existing
                    ? 'Update and link card'
                    : 'Create and link card'
                  : link
                    ? 'Review missing details'
                    : 'Review card'}
              </Button>
            </>
          )}
        {!preview && (
          <>
            {status?.configured && (!connected || error || link?.problem) && (
              <Button
                type="button"
                disabled={busy}
                onClick={() => void run('connect')}
              >
                {connected ? 'Reconnect' : 'Connect'} Basecamp
              </Button>
            )}
            {authorize && (
              <a
                className="text-sm underline"
                href={authorize}
                target="_blank"
                rel="noreferrer"
              >
                Continue to Basecamp
              </a>
            )}
            {(!connected || error || message) && (
              <Button
                type="button"
                variant="outline"
                disabled={busy}
                onClick={() => void run('status')}
              >
                Refresh connection
              </Button>
            )}
            {connected && (
              <Button
                type="button"
                variant="ghost"
                disabled={busy}
                onClick={() => {
                  if (
                    window.confirm(
                      'Disconnect Basecamp and remove all card links? Your Basecamp cards will stay intact.',
                    )
                  )
                    void run('disconnect');
                }}
              >
                Disconnect Basecamp
              </Button>
            )}
          </>
        )}
      </DialogContent>
    </Dialog>
  );
}
