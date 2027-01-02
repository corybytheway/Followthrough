// Created by Cory McCabe
'use client';

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import {
  ArrowUpRight,
  CheckSquare,
  Columns3,
  RefreshCw,
  Square,
} from 'lucide-react';
import { Button, buttonVariants } from '@/components/ui/button';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogTitle,
} from '@/components/ui/dialog';
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select';
import { Switch } from '@/components/ui/switch';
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

async function request<T>(
  task: Pick<Task, 'id' | 'updatedAt'>,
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
  const data = (await response.json()) as T & { error?: string };
  signal.throwIfAborted();
  if (!response.ok) throw new Error(data.error || 'Couldn’t reach Basecamp.');
  return data;
}

function message(reason: unknown) {
  return reason instanceof Error ? reason.message : 'Couldn’t reach Basecamp.';
}

export function BasecampButton({
  task,
  disabled,
}: {
  task: Task;
  disabled: boolean;
}) {
  const { id, updatedAt } = task;
  const [status, setStatus] = useState<Status>();
  const [open, setOpen] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const current = useRef<AbortController | null>(null);
  const link = status?.link;
  const active = task.status !== 'done' && task.status !== 'archived';

  useEffect(() => {
    if (open || busy) return;
    const load = () => {
      current.current?.abort();
      const controller = new AbortController();
      current.current = controller;
      request<Status>({ id, updatedAt }, 'status', controller.signal)
        .then((result) => {
          if (controller.signal.aborted) return;
          setStatus(result);
          if (!result.link) setError('');
        })
        .catch((reason) => {
          if (!controller.signal.aborted) setError(message(reason));
        });
    };
    load();
    window.addEventListener('focus', load);
    return () => {
      current.current?.abort();
      window.removeEventListener('focus', load);
    };
  }, [id, updatedAt, open, busy]);

  async function recover(action: 'unlink' | 'resume') {
    if (busy || !link) return;
    if (
      action === 'unlink' &&
      !confirm(
        'Only clear this if no card was created. Sending again could create a duplicate.',
      )
    )
      return;
    setBusy(true);
    setError('');
    try {
      setStatus(
        await request<Status>(task, action, new AbortController().signal, {
          cardUrl: link.url ?? '',
        }),
      );
    } catch (reason) {
      setError(message(reason));
    } finally {
      setBusy(false);
    }
  }

  if (link) {
    return (
      <>
        {link.url ? (
          <a
            className={buttonVariants({ variant: 'secondary', size: 'lg' })}
            href={link.url}
            target="_blank"
            rel="noreferrer"
          >
            <ArrowUpRight /> Open in Basecamp
          </a>
        ) : (
          <>
            <p className="secondary-text">
              Creation wasn’t confirmed. Check Basecamp before trying again.
            </p>
            <Button
              type="button"
              variant="outline"
              disabled={busy}
              onClick={() => void recover('unlink')}
            >
              Clear pending send
            </Button>
          </>
        )}
        {active && link.phase === 'sending' && (
          <>
            <p className="secondary-text">
              The card was created, but some subtasks didn’t send.
            </p>
            <Button
              type="button"
              variant="outline"
              disabled={disabled || busy}
              onClick={() => void recover('resume')}
            >
              Retry subtasks
            </Button>
          </>
        )}
        {(link.problem || error) && (
          <p className="form-error" role="alert">
            {error || link.problem}{' '}
            <Link
              className="basecamp-link"
              href="/settings/basecamp"
              target="_blank"
              rel="noreferrer"
            >
              Basecamp settings
            </Link>
          </p>
        )}
      </>
    );
  }
  if (!active) return null;
  if (!status)
    return error ? (
      <Link
        className="basecamp-link"
        href="/settings/basecamp"
        target="_blank"
        rel="noreferrer"
      >
        Basecamp settings
      </Link>
    ) : null;
  if (!status.accounts.length)
    return status.configured || status.canSetUp ? (
      <Link
        className="basecamp-link"
        href="/settings/basecamp"
        target="_blank"
        rel="noreferrer"
      >
        {status.configured ? 'Connect' : 'Set up'} Basecamp{' '}
        <ArrowUpRight className="inline size-4" />
      </Link>
    ) : null;
  return (
    <>
      <Button
        type="button"
        className="basecamp-action"
        disabled={disabled}
        onClick={() => setOpen(true)}
      >
        <Columns3 /> Send to Basecamp
      </Button>
      {open && (
        <BasecampDialog
          task={task}
          status={status}
          disabled={disabled}
          close={(created) => {
            if (created) setStatus(created);
            setOpen(false);
          }}
        />
      )}
    </>
  );
}

function DestinationField({
  label,
  options,
  value,
  select,
}: {
  label: string;
  options: Account[];
  value: string;
  select: (id: string) => void;
}) {
  return (
    <div className="grid min-w-0 gap-1">
      <span className="text-xs font-medium text-muted-foreground">{label}</span>
      {options.length === 1 ? (
        <span>{options[0].name}</span>
      ) : (
        <Select
          items={options.map((item) => ({ value: item.id, label: item.name }))}
          value={value || null}
          onValueChange={(id) => {
            if (id) select(id);
          }}
        >
          <SelectTrigger aria-label={label} className="w-full">
            <SelectValue placeholder="Choose a Card Table" />
          </SelectTrigger>
          <SelectContent>
            {options.map((item) => (
              <SelectItem key={item.id} value={item.id}>
                {item.name}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      )}
    </div>
  );
}

type Selection = {
  accountId: string;
  board?: Board;
  includeSource: boolean;
};

function cardFields({ accountId, board, includeSource }: Selection) {
  return {
    accountId,
    boardId: board?.id,
    projectId: board?.projectId,
    includeSource,
  };
}

function BasecampDialog({
  task,
  status,
  disabled,
  close,
}: {
  task: Task;
  status: Status;
  disabled: boolean;
  close: (created?: Status) => void;
}) {
  const { id, updatedAt } = task;
  const [selection, setSelection] = useState<Selection>({
    accountId:
      status.accounts.find((a) => a.id === status.defaultAccount)?.id ??
      status.accounts[0].id,
    includeSource: false,
  });
  const [boards, setBoards] = useState<Board[]>([]);
  const [draft, setDraft] = useState<{ choice: Selection; card: Preview }>();
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [sending, setSending] = useState(false);
  const posting = useRef(false);
  const { accountId, board, includeSource } = selection;
  const boardId = board?.id ?? '';
  const preview = draft?.card;
  const ready = draft?.choice === selection && !!boardId && !error && !disabled;

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    request<{ boards: Board[] }>({ id, updatedAt }, 'boards', signal, {
      accountId,
    })
      .then(({ boards: options }) => {
        if (signal.aborted) return;
        setBoards(options);
        if (!options.length) {
          setError('No matching Card Table. Check your project access.');
          return;
        }
        const preferred = options.find(
          (b) =>
            b.id === status.defaultBoard && accountId === status.defaultAccount,
        );
        setSelection((prev) => {
          const selected =
            options.find((b) => b.id === prev.board?.id) ??
            preferred ??
            (options.length === 1 ? options[0] : undefined);
          return {
            accountId,
            board: selected,
            includeSource:
              prev.includeSource &&
              selected?.id === prev.board?.id &&
              selected?.projectId === prev.board?.projectId,
          };
        });
      })
      .catch((reason) => {
        if (!signal.aborted) setError(message(reason));
      });
    return () => controller.abort();
  }, [
    accountId,
    id,
    updatedAt,
    status.defaultAccount,
    status.defaultBoard,
    attempt,
  ]);

  useEffect(() => {
    if (!selection.board) return;
    const controller = new AbortController();
    const { signal } = controller;
    request<{ preview: Preview }>(
      { id, updatedAt },
      'preview',
      signal,
      cardFields(selection),
    )
      .then((result) => {
        if (!signal.aborted)
          setDraft({ choice: selection, card: result.preview });
      })
      .catch((reason) => {
        if (!signal.aborted) setError(message(reason));
      });
    return () => controller.abort();
  }, [selection, id, updatedAt]);

  async function create() {
    if (!ready || !preview || posting.current) return;
    posting.current = true;
    setSending(true);
    const { signal } = new AbortController();
    try {
      const result = await request<Status>(task, 'send', signal, {
        ...cardFields(selection),
        fingerprint: preview.fingerprint,
      });
      if (!result.link) throw new Error('Basecamp didn’t confirm this card.');
      close(result);
    } catch (reason) {
      // A lost response can still mean a card exists. Refresh before permitting a retry.
      const latest = await request<Status>(task, 'status', signal).catch(
        () => null,
      );
      if (latest?.link) {
        close(latest);
        return;
      }
      setError(message(reason));
      setDraft(undefined);
    } finally {
      posting.current = false;
      setSending(false);
    }
  }

  return (
    <Dialog
      open
      onOpenChange={(value) => {
        if (!value && !posting.current) close();
      }}
    >
      <DialogContent
        showCloseButton={false}
        className="flex max-h-[90dvh] text-foreground flex-col gap-0 overflow-hidden p-0 sm:max-w-lg"
      >
        <div className="flex items-center justify-between gap-3 px-5 pt-4">
          <DialogTitle className="font-semibold">Send to Basecamp</DialogTitle>
          <Button
            variant="secondary"
            type="button"
            disabled={sending}
            onClick={() => close()}
          >
            Close
          </Button>
        </div>
        <DialogDescription className="sr-only">
          Create a new card from the saved task.
        </DialogDescription>
        <fieldset
          className="grid min-w-0 gap-4 overflow-y-auto p-5 [overflow-wrap:anywhere]"
          disabled={sending}
        >
          <div className="flex flex-wrap justify-between gap-3">
            <div className="min-w-0 flex-1">
              <p className="mb-1 text-xs font-medium text-muted-foreground">
                Task
              </p>
              <p className="font-semibold">{task.title}</p>
            </div>
            {task.dueDate && (
              <div>
                <p className="mb-1 text-xs font-medium text-muted-foreground">
                  Due date
                </p>
                <time dateTime={task.dueDate}>
                  {new Date(task.dueDate + 'T12:00:00').toLocaleDateString(
                    undefined,
                    { month: 'short', day: 'numeric', year: 'numeric' },
                  )}
                </time>
              </div>
            )}
          </div>
          <div className="grid min-w-0 gap-3 rounded-xl bg-muted p-4">
            <DestinationField
              label="Account"
              options={status.accounts}
              value={accountId}
              select={(id) => {
                if (accountId === id) return;
                setError('');
                setDraft(undefined);
                setBoards([]);
                setSelection({
                  accountId: id,
                  includeSource: false,
                });
              }}
            />
            {boards.length > 0 && (
              <>
                <hr />
                <DestinationField
                  label="Project and Card Table"
                  options={boards}
                  value={boardId}
                  select={(id) => {
                    if (boardId === id) return;
                    setError('');
                    setDraft(undefined);
                    setSelection({
                      accountId,
                      board: boards.find((b) => b.id === id),
                      includeSource: false,
                    });
                  }}
                />
                {(status.iosTriage || preview?.column) && (
                  <p className="text-xs text-muted-foreground">
                    New cards go to{' '}
                    {status.iosTriage ? 'Triage' : preview?.column}.
                  </p>
                )}
              </>
            )}
          </div>
          {error ? (
            <div className="grid justify-items-start gap-2">
              <p className="form-error" role="alert">
                {error}
              </p>
              <Button
                variant="outline"
                type="button"
                onClick={() => {
                  setError('');
                  setDraft(undefined);
                  setAttempt((n) => n + 1);
                }}
              >
                Try again
              </Button>
              <Link
                href="/settings/basecamp"
                target="_blank"
                rel="noreferrer"
                className="basecamp-link"
              >
                Basecamp settings
              </Link>
            </div>
          ) : preview ? (
            <>
              {preview.notes && (
                <div>
                  <p className="mb-1 text-xs font-medium text-muted-foreground">
                    Notes
                  </p>
                  <p className="whitespace-pre-wrap">{preview.notes}</p>
                </div>
              )}
              {!!preview.steps.length && (
                <div className="grid gap-1.5">
                  <p className="text-xs font-medium text-muted-foreground">
                    Subtasks
                  </p>
                  {preview.steps.map((step) => {
                    const Icon = step.done ? CheckSquare : Square;
                    return (
                      <div className="flex items-start gap-2" key={step.id}>
                        <Icon
                          className="mt-0.5 size-4 shrink-0 text-muted-foreground"
                          aria-label={step.done ? 'Completed' : 'Open'}
                        />
                        <span className={step.done ? 'line-through' : ''}>
                          {step.title}
                        </span>
                      </div>
                    );
                  })}
                  <p className="text-sm text-muted-foreground">
                    Check or uncheck a step in either app. Your team will see
                    the change in Basecamp.
                  </p>
                </div>
              )}
              {task.source && (
                <div className="grid gap-2">
                  <label
                    htmlFor="basecamp-original"
                    className="flex items-center justify-between gap-3"
                  >
                    Include original input
                    <Switch
                      id="basecamp-original"
                      checked={includeSource}
                      disabled={sending}
                      onCheckedChange={(value) =>
                        setSelection({ ...selection, includeSource: value })
                      }
                    />
                  </label>
                  {includeSource && (
                    <p className="whitespace-pre-wrap">{task.source}</p>
                  )}
                </div>
              )}
            </>
          ) : (
            (!boards.length || boardId) && (
              <output className="text-muted-foreground">Loading card…</output>
            )
          )}
        </fieldset>
        <div className="grid shrink-0 gap-3 border-t p-5">
          <p className="flex items-start gap-2 text-xs leading-relaxed text-muted-foreground">
            <RefreshCw
              className="mt-0.5 size-3.5 shrink-0"
              aria-hidden="true"
            />
            Moving the card to Done in Basecamp completes this Followthrough
            task. Moving it back won’t reopen it.
          </p>
          <Button
            type="button"
            className="basecamp-action"
            disabled={!ready || sending}
            onClick={() => void create()}
          >
            {sending ? 'Creating…' : 'Create'}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
