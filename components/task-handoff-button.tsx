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
import {
  launchAssistant,
  preparePasteHandoff,
  readHandoffResponse,
  type LaunchTarget,
} from '@/lib/assistant-launch';

type PreparedHandoff = {
  destination: ReturnType<typeof assistantDestination>;
  prompt: string;
  signal: AbortSignal;
};
type Stage =
  | { kind: 'choose' | 'preparing' }
  | { kind: 'error'; message: string }
  | {
      kind: 'copy';
      handoff: PreparedHandoff;
      copied: boolean;
      target: LaunchTarget;
    }
  | {
      kind: 'launch';
      handoff: PreparedHandoff;
      refreshing?: boolean;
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

  function dismiss() {
    request.current?.abort();
    setStage(null);
  }

  function open(handoff: PreparedHandoff, target: LaunchTarget) {
    if (handoff.signal.aborted) return;
    const { destination } = handoff;
    try {
      if (target === 'browser') {
        window.location.assign(destination.browserUrl);
        setStage(null);
        return;
      }
      const result = launchAssistant(destination);
      setStage(
        result === 'navigated' ? null : { kind: 'launch', handoff, result },
      );
    } catch {
      setStage({
        kind: 'error',
        message: `Could not open ${destination.name}. Try again.`,
      });
    }
  }

  async function launch(
    handoff: PreparedHandoff,
    action: 'initial' | LaunchTarget,
  ) {
    if (!handoff.destination.requiresPaste) {
      open(handoff, action === 'browser' ? 'browser' : 'app');
      return;
    }
    if (stage?.kind === 'launch') setStage({ ...stage, refreshing: true });
    const next = await preparePasteHandoff(
      handoff.prompt,
      action,
      handoff.signal,
    );
    if (!next) return;
    if (next.kind === 'copy') setStage({ ...next, handoff });
    else open(handoff, next.target);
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
      await launch({ destination, prompt: handoff.prompt, signal }, 'initial');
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
    const { handoff, result, refreshing } = stage;
    const { destination } = handoff;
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
            onClick={dismiss}
          >
            <X />
          </Button>
        </div>
        <div className="flex flex-wrap gap-2">
          <Button
            type="button"
            className="do-task-button grow"
            disabled={saving || refreshing}
            onClick={() => void launch(handoff, 'app')}
          >
            Open {destination.name}
          </Button>
          <Button
            type="button"
            className="grow"
            variant="outline"
            disabled={saving || refreshing}
            onClick={() => void launch(handoff, 'browser')}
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
          prompt={stage.handoff.prompt}
          destination={stage.handoff.destination}
          target={stage.target}
          initiallyCopied={stage.copied}
          onOpenChange={(visible) => {
            if (!visible) dismiss();
          }}
          onContinue={() => open(stage.handoff, stage.target)}
        />
      )}
    </>
  );
}
