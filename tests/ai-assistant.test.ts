// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { AI_ASSISTANTS, aiAssistant, assistantDestination, assistantNeedsPaste } from '../lib/ai-assistant';
import { launchAssistant, preparePasteHandoff } from '../lib/assistant-launch';
import { initialWorkspace } from '../lib/model';
import { settingsInput } from '../lib/validation';
import {
  workHoursSettingsChanges,
  refreshedWorkHoursDraft,
} from '../lib/settings-client';

void test('existing accounts keep the ChatGPT default and invalid preferences cannot become URLs', () => {
  for (const value of [
    undefined,
    null,
    '',
    'https://evil.example',
    'unrecognized',
  ])
    assert.equal(aiAssistant(value), 'chatgpt');
  const original = initialWorkspace().settings;
  assert.equal(
    settingsInput({ aiAssistant: 'claude' }, original).aiAssistant,
    'claude',
  );
  assert.throws(() => settingsInput({ aiAssistant: 'unsupported' }, original));
});

void test('changing assistant preferences preserves existing custom planning durations', () => {
  const original = { ...initialWorkspace().settings, breakEveryMinutes: 75, breakMinutes: 17 };
  const updated = settingsInput({ askForAssistant: true }, original);
  assert.deepEqual(updated, { ...original, askForAssistant: true });
  assert.deepEqual(settingsInput({ aiAssistant: 'copilot' }, updated), { ...updated, aiAssistant: 'copilot' });
  assert.throws(() => settingsInput({ askForAssistant: true, breakMinutes: 14 }, original));
});

void test('work-hours drafts preserve a preference changed on another client', () => {
  const baseline = initialWorkspace().settings;
  const draft = { ...baseline, workStart: '10:00' };
  const fresh = { ...baseline, aiAssistant: 'claude' as const };
  const merged = refreshedWorkHoursDraft(draft, baseline, fresh);
  assert.equal(merged.aiAssistant, 'claude');
  assert.equal(merged.workStart, '10:00');
  assert.deepEqual(workHoursSettingsChanges(merged, fresh), {
    workStart: '10:00',
  });
});

void test('each assistant preserves Unicode in supported prompt links and keeps full long briefs for paste', () => {
  const prompt = 'Do this ⚡️: & + ? #\nNotes ✨\r\nExact original input.';
  for (const { id: assistant } of AI_ASSISTANTS) {
    const destination = assistantDestination(prompt, assistant);
    assert.equal(destination.assistant, assistant);
    if (assistantNeedsPaste(assistant)) {
      assert.equal(destination.requiresPaste, true);
      if (assistant === 'grok') {
        assert.equal(destination.browserPrefillsPrompt, true);
        assert.equal(new URL(destination.browserUrl).searchParams.get('q'), prompt);
        assert.equal(destination.appUrl, 'xai-grok://');
        assert.equal(new URL(destination.browserUrl).searchParams.get('stay_in_browser'), 'true');
        assert.equal(new URL(destination.mobileAppUrl).searchParams.has('stay_in_browser'), false);
        assert.equal(new URL(destination.mobileAppUrl).searchParams.get('q'), prompt);
      } else {
        assert.equal(new URL(destination.browserUrl).search, '');
        assert.equal(destination.browserPrefillsPrompt, false);
      }
      assert.ok(destination.mobileAppUrl.startsWith('https://'));
    } else {
      assert.equal(
        new URL(destination.browserUrl).searchParams.get(
          assistant === 'claude' ? 'q' : 'prompt',
        ),
        prompt,
      );
      if (assistant === 'gemini_ai_studio') {
        assert.equal(destination.appUrl, null);
        assert.equal(new URL(destination.browserUrl).host, 'aistudio.google.com');
        assert.equal(destination.mobileAppUrl, destination.browserUrl);
      } else {
        assert.equal(
          new URL(destination.appUrl!).searchParams.get(
            assistant === 'claude' ? 'q' : 'prompt',
          ),
          prompt,
        );
      }
    }
    const long = assistantDestination(prompt.repeat(700), assistant);
    assert.equal(long.requiresPaste, true);
    assert.equal(long.browserPrefillsPrompt, false);
    assert.ok(long.browserUrl.length < 7000);
    assert.ok(!long.browserUrl.includes('/codex/context'));
  }
});

function launcher(
  assistant: (typeof AI_ASSISTANTS)[number]['id'],
  platform: 'macos' | 'ios' | 'web' = 'macos',
  active = true,
  fail = false,
) {
  const destination = assistantDestination('Review ⚡ & café + test', assistant);
  const opened: string[] = [];
  const result = launchAssistant(destination, {
    platform, active,
    open: (url) => {
      opened.push(url);
      if (fail) throw new Error('No handler');
    },
  });
  return { result, opened, destination };
}

void test('Mac launches only the selected app and leaves browser fallback to the user', () => {
  for (const assistant of ['chatgpt', 'claude', 'grok'] as const) {
    const { result, opened, destination } = launcher(assistant);
    assert.equal(result, 'attempted');
    assert.deepEqual(opened, [destination.appUrl]);
    assert.ok(!opened.includes(destination.browserUrl));
  }
  assert.match(launcher('chatgpt').opened[0], /^codex:\/\/new\?/);
  assert.match(launcher('claude').opened[0], /^claude:\/\/claude\.ai\/new\?/);
});

void test('an expired gesture waits for a direct click and a blocked protocol can be retried', () => {
  const slow = launcher('claude', 'macos', false);
  assert.equal(slow.result, 'ready');
  assert.deepEqual(slow.opened, []);
  const denied = launcher('claude', 'macos', true, true);
  assert.equal(denied.result, 'blocked');
  assert.deepEqual(denied.opened, [slow.destination.appUrl]);
  const retry = launcher('claude');
  assert.deepEqual(retry.opened, [slow.destination.appUrl]);
  assert.equal(retry.result, 'attempted');
});

void test('paste handoffs confirm once and restore the entire brief before either retry', async () => {
  const prompt = 'Fictional task ⚡ + café. '.repeat(400) + 'End of task';
  const { signal } = new AbortController();
  let clipboard = '';
  const write = async (text: string) => { clipboard = text; };
  assert.deepEqual(await preparePasteHandoff(prompt, 'initial', signal, write), {
    kind: 'copy', copied: true, target: 'app',
  });
  for (const target of ['app', 'browser'] as const) {
    clipboard = 'unrelated text';
    const next = await preparePasteHandoff(prompt, target, signal, write);
    assert.equal(clipboard, prompt);
    assert.deepEqual(next, { kind: 'open', target });
  }
});

void test('clipboard denial keeps the chosen retry destination for manual copying', async () => {
  const { signal } = new AbortController();
  const denied = async () => { throw new Error('Clipboard denied'); };
  for (const target of ['app', 'browser'] as const) {
    assert.deepEqual(await preparePasteHandoff('Task', target, signal, denied), {
      kind: 'copy', copied: false, target,
    });
  }
});

void test('dismissing a pending clipboard write cancels the launch and any further copies', async () => {
  const controller = new AbortController();
  let writes = 0;
  const write = async () => { writes++; };
  const pending = preparePasteHandoff('Task', 'app', controller.signal, write);
  controller.abort();
  assert.equal(await pending, null);
  assert.equal(await preparePasteHandoff('Task', 'browser', controller.signal, write), null);
  assert.equal(writes, 1);
});

void test('Mac paste destinations use associated app paths without submitting the task', () => {
  for (const [assistant, url] of [
    ['gemini', 'https://gemini.google.com/chat'],
    ['perplexity', 'https://www.perplexity.ai/search/'],
    ['copilot', 'https://copilot.microsoft.com/tasks'],
  ] as const) {
    const { result, opened, destination } = launcher(assistant);
    assert.equal(destination.requiresPaste, true);
    assert.equal(result, 'attempted');
    assert.deepEqual(opened, [url]);
    assert.notEqual(url, destination.browserUrl);
  }
});

void test('other desktops retain provider links and iOS keeps its universal links', () => {
  for (const { id } of AI_ASSISTANTS) {
    const desktop = launcher(id, 'web');
    assert.deepEqual(desktop.opened, [desktop.destination.appUrl ?? desktop.destination.browserUrl]);
    const mobile = launcher(id, 'ios', false);
    assert.equal(mobile.result, 'navigated');
    assert.deepEqual(mobile.opened, [mobile.destination.mobileAppUrl]);
  }
});

void test('AI Studio remains browser-only, even after a slow response', () => {
  const { result, opened, destination } = launcher('gemini_ai_studio', 'macos', false);
  assert.equal(result, 'navigated');
  assert.deepEqual(opened, [destination.browserUrl]);
});


void test('all seven choices are accepted and update only the shared preference', () => {
  const original = initialWorkspace().settings;
  assert.equal(AI_ASSISTANTS.length, 7);
  for (const { id } of AI_ASSISTANTS) {
    assert.deepEqual(settingsInput({ aiAssistant: id }, original), { ...original, aiAssistant: id });
  }
});
