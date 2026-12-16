// Created by Cory McCabe
'use client';
import { useEffect, useState } from 'react';
import {
  AI_ASSISTANTS,
  aiAssistant,
  type AIAssistant,
} from '@/lib/ai-assistant';
import { Switch } from '@/components/ui/switch';
import { NativeSelect } from '@/components/ui/native-select';
import { assistantPlatform, assistantSettingsInstructions, type AssistantPlatform } from '@/lib/assistant-instructions';

type AssistantPatch = { aiAssistant: AIAssistant } | { askForAssistant: boolean };

export function AIAssistantSettings({
  value,
  askForAssistant = false,
  save,
}: {
  value: unknown;
  askForAssistant?: boolean;
  save: (patch: AssistantPatch) => Promise<unknown>;
}) {
  const [pending, setPending] = useState<AssistantPatch | null>(null);
  const current = pending && 'aiAssistant' in pending ? pending.aiAssistant : aiAssistant(value);
  const ask = pending && 'askForAssistant' in pending ? pending.askForAssistant : askForAssistant;
  const [error, setError] = useState('');
  const [platform, setPlatform] = useState<AssistantPlatform>('web');
  useEffect(() => { setPlatform(assistantPlatform(navigator.userAgent, navigator.maxTouchPoints)); }, []);
  async function update(patch: AssistantPatch) {
    setPending(patch);
    setError('');
    try {
      await save(patch);
    } catch (error) {
      setError(
        error instanceof Error
          ? error.message
          : 'Could not save your AI assistant. Try again.',
      );
    } finally {
      setPending(null);
    }
  }
  return (
    <section className="settings-card editor-form">
      <h2>Hand off your tasks</h2>
      <label className="field">
        <span>AI assistant</span>
        <NativeSelect
          aria-label="AI assistant"
          value={current}
          disabled={pending !== null}
          onChange={(event) => void update({ aiAssistant: event.target.value as AIAssistant })}
        >
          {AI_ASSISTANTS.map((assistant) => (
            <option key={assistant.id} value={assistant.id}>
              {assistant.name}
            </option>
          ))}
        </NativeSelect>
      </label>
      <label className="flex items-center justify-between gap-3">
        <span>Ask every time</span>
        <Switch
          checked={ask}
          disabled={pending !== null}
          onCheckedChange={(checked) => void update({ askForAssistant: checked })}
        />
      </label>
      <p className="secondary-text">
        {ask
          ? 'Choose an assistant each time you use “Do this for me.” Your default stays the same.'
          : 'Where tasks go when you choose “Do this for me.”'}{' '}
        Your settings sync across web, Mac, and iPhone.
      </p>
      {!ask && <p className="secondary-text">{assistantSettingsInstructions(current, platform)}</p>}
      {error && (
        <p className="form-error" role="alert">
          {error}
        </p>
      )}
    </section>
  );
}
