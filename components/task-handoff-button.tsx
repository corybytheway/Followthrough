// Created by Cory McCabe
'use client';

import { useEffect, useRef, useState } from 'react';
import { Loader2, Sparkles, X } from 'lucide-react';
import {
  AssistantChooser,
  TaskHandoffDialog,
} from '@/components/task-handoff-dialog';
import { Button } from '@/components/ui/button';
import { assistantDestination, type AIAssistant } from '@/lib/ai-assistant';
import { launchAssistant, readHandoffResponse } from '@/lib/assistant-launch';

type Destination = ReturnType<typeof assistantDestination>;
type Stage =
  | { kind: 'choose' | 'preparing' }
  | { kind: 'error'; message: string }
  | { kind: 'copy'; destination: Destination; prompt: string; copied: boolean }
  | {
      kind: 'launch';
      destination: Destination;
      result: 'attempted' | 'ready' | 'blocked';
    };

export function TaskHandoffButton({
  target,
  preference,
  ask,
  saving,
  dirty,
  onConflict,
}: {
  target: { id: string; expectedUpdatedAt: string };
  preference?: AIAssistant;
  ask?: boolean;
  saving: boolean;
  dirty: boolean;
  onConflict: (signal: AbortSignal) => Promise<void>;
}) {
  const [stage, setStage] = useState<Stage | null>(null);
  const request = useRef<AbortController | null>(null);
  const preferred = assistantDestination('', preference);
  const preparing = stage?.kind === 'preparing';

  useEffect(() => () => request.current?.abort(), []);

  function open(destination: Destination) {
    try {
      const result = launchAssistant(destination);
      setStage(
        result === 'navigated' ? null : { kind: 'launch', destination, result },
      );
    } catch {
      setStage({
        kind: 'error',
        message: `Could not open ${destination.name}. Try again.`,
      });
    }
  }

  async function prepare(assistant?: AIAssistant) {
    if (saving || preparing) return;
    if (dirty) {
      setStage({
        kind: 'error',
        message: 'Save your changes before handing off this task.',
      });
      return;
    }
    if (!assistant && ask) {
      setStage({ kind: 'choose' });
      return;
    }

    setStage({ kind: 'preparing' });
    const controller = new AbortController();
    request.current?.abort();
    request.current = controller;
    const { signal } = controller;
    try {
      const response = await fetch('/api/codex/handoff', {
        method: 'POST',
        signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ...target, assistant }),
      });
      const handoff = await readHandoffResponse(response, assistant, () =>
        onConflict(signal),
      );
      if (signal.aborted) return;
      if (!handoff) {
        setStage({ kind: 'choose' });
        return;
      }
      const destination = assistantDestination(
        handoff.prompt,
        handoff.assistant,
      );
      if (!destination.requiresPaste) {
        open(destination);
        return;
      }
      let copied = false;
      try {
        await navigator.clipboard.writeText(handoff.prompt);
        copied = true;
      } catch {
        /* The dialog offers manual copying. */
      }
      if (!signal.aborted)
        setStage({ kind: 'copy', destination, prompt: handoff.prompt, copied });
    } catch (error) {
      if (!signal.aborted)
        setStage({
          kind: 'error',
          message:
            error instanceof Error
              ? error.message
              : 'Could not prepare this task. Try again.',
        });
    }
  }

  if (stage?.kind === 'launch') {
    const { destination, result } = stage;
    return (
      <div className="grid gap-2">
        <div className="flex items-center justify-between gap-2">
          <p role="status" className="text-sm">
            {result === 'ready'
              ? `Your task is ready for ${destination.name}.`
              : result === 'blocked'
                ? `Your browser blocked the ${destination.name} app.`
                : `If ${destination.name} didn’t open, try again or use your browser.`}
          </p>
          <Button
            type="button"
            variant="ghost"
            size="icon-sm"
            aria-label="Dismiss launch options"
            onClick={() => setStage(null)}
          >
            <X />
          </Button>
        </div>
        <div className="flex flex-wrap gap-2">
          <Button
            type="button"
            className="do-task-button grow"
            disabled={saving}
            onClick={() => open(destination)}
          >
            Open {destination.name}
          </Button>
          <Button
            type="button"
            className="grow"
            variant="outline"
            disabled={saving}
            onClick={() => window.location.assign(destination.browserUrl)}
          >
            Open in browser
          </Button>
        </div>
      </div>
    );
  }

  return (
    <>
      <Button
        type="button"
        className="do-task-button"
        disabled={preparing || saving}
        onClick={() => void prepare()}
      >
        {preparing ? <Loader2 className="spin" /> : <Sparkles />}
        {preparing ? 'Opening assistant…' : 'Do this for me'}
      </Button>
      {stage?.kind === 'error' ? (
        <p className="form-error" role="alert">
          {stage.message}
        </p>
      ) : (
        !ask &&
        !preferred.browserPrefillsPrompt && (
          <p className="secondary-text">
            Copy task details and open {preferred.name}
          </p>
        )
      )}
      {stage?.kind === 'choose' && (
        <AssistantChooser
          onCancel={() => setStage(null)}
          onSelect={(id) => void prepare(id)}
        />
      )}
      {stage?.kind === 'copy' && (
        <TaskHandoffDialog
          open
          prompt={stage.prompt}
          destination={stage.destination}
          initiallyCopied={stage.copied}
          onOpenChange={(visible) => {
            if (!visible) {
              request.current?.abort();
              setStage(null);
            }
          }}
          onContinue={() => {
            if (!request.current?.signal.aborted) open(stage.destination);
          }}
        />
      )}
    </>
  );
}
