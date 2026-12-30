// Created by Cory McCabe
import * as modes from '../lib/membership-mode';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import test, { type TestContext } from 'node:test';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import * as checklist from '../lib/ai-checklist';
import * as capture from '../lib/capture';
import * as dependencies from '../lib/capture-dependencies';
import * as captureStatus from '../lib/capture-status';
import * as emailProjects from '../lib/email-project-matching';
import * as emailTasks from '../lib/email-task-reconciliation';
import { consumeFreeUse } from '../lib/membership';
import type * as Policy from '../lib/membership-policy';
import * as model from '../lib/model';
import * as keywords from '../lib/project-keywords';
import * as scheduler from '../lib/scheduler';
import * as validation from '../lib/validation';

function load<T>(path: string, dependencies: Record<string, unknown>) {
  const source = ts.transpileModule(
    readFileSync(new URL(path, import.meta.url), 'utf8'),
    {
      compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
      },
    },
  ).outputText;
  const exports = {} as T;
  compileFunction(source, ['require', 'exports'])((name: string) => {
    if (name === './membership-mode') return modes;
    assert.ok(name in dependencies, 'Unexpected dependency ' + name);
    return dependencies[name];
  }, exports);
  return exports;
}

function fixture() {
  const workspace = model.newAccountWorkspace();
  workspace.settings.timeZone = 'America/Chicago';
  workspace.firstTrialCaptureAt = '2026-12-01T00:00:00Z';
  const used: string[][] = [];
  const env = { FT_MEMBERSHIP_ENABLED: 'true' };
  const state = { status: 'free', captures: 6, permit: true };
  const calls: string[] = [];
  const policy = load<typeof Policy>('../lib/membership-policy.ts', {
    'cloudflare:workers': { env },
    './store': { readWorkspace: async () => ({ workspace }) },
    './membership': {
      readMembership: async (
        _env: unknown,
        owner: string,
        zone: string,
        marker: string,
      ) => {
        calls.push('verify');
        assert.deepEqual(
          [owner, zone, marker],
          ['mine', 'America/Chicago', workspace.firstTrialCaptureAt],
        );
        if (state.status === 'outage') throw new Error('offline');
        const pro = ['trial', 'paid', 'grace'].includes(state.status);
        return {
          status: state.status,
          hasPro: pro,
          features: { emailForwarding: pro, smartSuggestions: pro },
          freeUsage:
            state.status === 'free'
              ? { aiCapturesThisWeek: { used: state.captures, limit: 7 } }
              : null,
        };
      },
      consumeFreeUse: async (_env: unknown, ...keys: string[]) => {
        used.push(keys.slice(0, 4));
        return state.permit;
      },
    },
    './validation': validation,
  });
  const { POST } = load<typeof import('../app/api/email/capture/route')>(
    '../app/api/email/capture/route.ts',
    {
      'cloudflare:workers': { env },
      '@/lib/email-capture': {
        resendEmailEvent: () => ({
          to: 'sample@example.org',
          from: 'sender@example.org',
          emailId: 'inbound',
        }),
        authenticateEmailCapture: async () => calls.push('signature'),
        addressFromHeader: (v: string) => {
          calls.push('sender');
          return v;
        },
        retrieveResendEmail: async () => {
          calls.push('download');
          return { headers: {} };
        },
        emailTaskSource: () => 'email text',
        emailProjectContext: () => ({}),
      },
      '@/lib/email-connection': {
        findEmailConnection: () => ({
          ownerId: 'mine',
          allowedSenders: ['sender@example.org'],
        }),
      },
      '@/lib/email-confirmation': {
        confirmEmailCapture: () => {
          calls.push('receipt');
          return 'sent';
        },
      },
      '@/lib/save-capture': {
        saveNaturalLanguageCapture: () => {
          calls.push('capture');
          return { tasks: [{ id: 'task' }], projects: [], duplicate: false };
        },
      },
      '@/lib/http': {
        fail: (error: Error & { status?: number }) =>
          Response.json({}, { status: error.status ?? 500 }),
      },
      '@/lib/shortcut-capture': { tokenHash: () => 'hash' },
      '@/lib/membership-policy': policy,
    },
  );
  return {
    workspace,
    policy,
    env,
    state,
    used,
    calls,
    email: () =>
      POST(
        new Request('https://example.org/api/email/capture', {
          method: 'POST',
          body: '{}',
        }),
      ),
  };
}

void test('paused email verifies the signature and sender, then acknowledges without fetching content', async () => {
  const f = fixture();
  const response = await f.email();
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    ok: true,
    ignored: true,
    reason: 'forwarding_paused',
  });
  assert.deepEqual(f.calls, ['signature', 'sender', 'verify']);
  assert.equal(await f.policy.allowSmartSuggestions('mine'), false);
  f.state.status = 'paid';
  assert.equal((await f.email()).status, 200);
  assert.deepEqual(f.calls.slice(-3), ['download', 'capture', 'receipt']);
  assert.equal(await f.policy.allowSmartSuggestions('mine'), true);
});

void test('outages return a retryable error, while disabled rollout leaves email unchanged', async () => {
  const f = fixture();
  f.state.status = 'outage';
  assert.equal((await f.email()).status, 503);
  assert.deepEqual(f.calls, ['signature', 'sender', 'verify']);
  f.env.FT_MEMBERSHIP_ENABLED = 'false';
  assert.equal((await f.email()).status, 200);
  assert.deepEqual(f.calls.slice(-5), [
    'signature',
    'sender',
    'download',
    'capture',
    'receipt',
  ]);
});

void test('first capture and Pro do not spend Free limits, failed draft generation spends nothing', async () => {
  const f = fixture();
  for (const status of ['eligible', 'trial', 'paid', 'grace']) {
    f.state.status = status;
    assert.equal(await f.policy.allowForwarding('mine'), true);
    assert.equal(
      (await f.policy.captureMeter('mine', f.workspace, 'group'))?.kind,
      status === 'eligible' ? undefined : 'pro',
    );
    await f.policy.allowHandoff('mine', f.workspace, 'task');
  }
  f.state.status = 'free';
  const charge = await f.policy.captureMeter('mine', f.workspace, 'group');
  assert.equal(f.used.length, 0);
  assert.equal(charge?.kind, 'free');
  assert.equal(await charge.consume(), true);
  assert.deepEqual(f.used, [
    ['mine', 'America/Chicago', 'ai_capture', 'group'],
  ]);
  f.state.captures = 7;
  assert.equal(
    (await f.policy.captureMeter('mine', f.workspace, 'second'))?.kind,
    'exhausted',
  );
  f.state.permit = false;
  await assert.rejects(f.policy.allowHandoff('mine', f.workspace, 'next'), {
    status: 429,
  });
  assert.deepEqual(f.used.at(-1), [
    'mine',
    'America/Chicago',
    'handoff',
    'next',
  ]);
});

// Exercise the real capture pipeline and daily SQL with a mock AI provider.
function captureFixture(t: TestContext) {
  const f = fixture();
  t.mock.method(Date, 'now', () => Date.parse('2026-12-29T18:00:00Z'));
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  const migration = (name: string) =>
    readFileSync(
      new URL('../drizzle/' + name + '.sql', import.meta.url),
      'utf8',
    );
  db.exec(migration('0005_serious_madelyne_pryor'));
  db.exec(migration('0011_pro_ai_captures'));
  const DB = {
    prepare(sql: string) {
      const stmt = db.prepare(sql);
      return {
        bind: (...args: SQLInputValue[]) => ({
          run: () => ({ meta: stmt.run(...args) }),
          first: () => stmt.get(...args),
        }),
      };
    },
  };
  const usage = load<typeof import('../lib/ai-usage')>('../lib/ai-usage.ts', {
    'cloudflare:workers': { env: Object.assign(f.env, { DB }) },
    './validation': validation,
  });
  const drafts = load<typeof capture>('../lib/capture.ts', {
    './ai-usage': usage,
    './model': model,
    './project-keywords': keywords,
    './scheduler': scheduler,
    './capture-status': captureStatus,
    './capture-dependencies': dependencies,
    './ai-checklist': checklist,
    './email-project-matching': emailProjects,
    './email-task-reconciliation': emailTasks,
  });
  const { prepareCaptureDrafts } = load<
    typeof import('../lib/capture-pipeline')
  >('../lib/capture-pipeline.ts', {
    './capture': drafts,
    './email-task-reconciliation': emailTasks,
    './email-project-matching': emailProjects,
    './validation': validation,
    './membership-policy': f.policy,
  });
  const task = {
    title: 'Book a haircut',
    projectId: null,
    steps: ['Call the salon'],
    estimateMinutes: 10,
    priority: 'medium',
    dueDate: null,
    notBefore: null,
    notes: '',
    rationale: 'Quick call',
    blockedByTaskIndexes: [],
  };
  const text = JSON.stringify({ tasks: [task] });
  const provider = t.mock.method(globalThis, 'fetch', async () =>
    Response.json({ output: [{ content: [{ type: 'output_text', text }] }] }),
  );
  const prompt = (context?: import('../lib/capture-pipeline').CaptureContext) =>
    prepareCaptureDrafts(
      task.title,
      f.workspace,
      'mock',
      undefined,
      'mine',
      context,
    );
  const email = {
    email: {
      subject: task.title,
      body: 'Make an appointment',
      from: 'me@example.org',
      recipients: ['tasks@example.org'],
      inboundAddress: 'tasks@example.org',
    },
  };
  const counts = () =>
    db
      .prepare(
        "SELECT SUM(requests) AS normal, SUM(pro_capture_requests) AS pro FROM ai_usage WHERE owner_id = 'mine'",
      )
      .get();

  return { ...f, db, prompt, email, usage, counts, provider };
}

void test('Pro AI captures keep working past 100 without consuming email or Free usage', async (t) => {
  const f = captureFixture(t);
  const { prompt, email, provider, counts, usage } = f;
  f.state.status = 'paid';
  for (let i = 1; i <= 200; ++i)
    assert.equal((await prompt())[0].captureMode, 'ai', 'prompt ' + i);
  assert.equal(provider.mock.callCount(), 200);
  assert.equal(counts()?.pro, 200);
  assert.equal(counts()?.normal, 0);
  assert.equal((await prompt(email))[0].captureMode, 'ai');
  assert.equal(counts()?.normal, 1);
  assert.equal(f.used.length, 0);
  assert.equal(await usage.aiUsageStatus('mine'), undefined);

  // A same-day downgrade keeps the seventh Free capture available.
  f.state.status = 'free';
  assert.equal((await prompt())[0].captureMode, 'ai');
  assert.equal(f.used.length, 1);
  f.state.captures = 7;
  assert.equal((await prompt())[0].captureMode, 'basic');
  assert.equal(counts()?.normal, 2);
  assert.equal(provider.mock.callCount(), 202);
});

void test('verified Pro and trial captures work with an exhausted daily budget', async (t) => {
  const f = captureFixture(t);
  const { db, prompt, email, provider, counts, usage } = f;
  db.exec(
    "INSERT INTO ai_usage (owner_id, day, requests) VALUES ('mine', '2026-12-29', 100)",
  );
  for (const status of ['paid', 'trial', 'grace']) {
    f.state.status = status;
    assert.equal((await prompt())[0].captureMode, 'ai');
  }
  assert.equal(counts()?.pro, 3);
  await assert.rejects(prompt(email), { status: 429 });
  f.env.FT_MEMBERSHIP_ENABLED = 'false';
  assert.equal((await prompt())[0].captureMode, 'basic');
  assert.equal((await usage.aiUsageStatus('mine'))?.used, 100);
  assert.equal(provider.mock.callCount(), 3);
});

void test('membership verification is required, but a failed counter cannot block Pro', async (t) => {
  const f = captureFixture(t);
  const { db, prompt, provider } = f;
  f.state.status = 'outage';
  assert.equal((await prompt())[0].captureMode, 'basic');
  assert.equal(provider.mock.callCount(), 0);
  f.state.status = 'paid';
  db.exec('DROP TABLE ai_usage');
  const warning = t.mock.method(console, 'warn', () => {});
  assert.equal((await prompt())[0].captureMode, 'ai');
  assert.equal(warning.mock.callCount(), 1);
  assert.equal(provider.mock.callCount(), 1);
  assert.equal(f.used.length, 0);
});

void test('one multi-task prompt spends the seventh capture, then basic capture preserves the eighth', async () => {
  const f = fixture();
  let requests = 0;
  const { prepareCaptureDrafts } = load<
    typeof import('../lib/capture-pipeline')
  >('../lib/capture-pipeline.ts', {
    './capture': {
      ...capture,
      aiDrafts: async (source: string) => {
        requests++;
        return ['Buy groceries', 'Call the bank'].map((title) => ({
          ...capture.basicDraft(source, f.workspace),
          title,
          steps: [title],
          captureMode: 'ai',
          mode: 'ai',
          blockedByTaskIndexes: [],
        }));
      },
    },
    './email-task-reconciliation': {},
    './email-project-matching': {},
    './validation': validation,
    './membership-policy': f.policy,
  });
  const prompt = (source: string, group: string) =>
    prepareCaptureDrafts(
      source,
      f.workspace,
      'sample',
      undefined,
      'mine',
      undefined,
      group,
    );
  const seventh = await prompt('Buy groceries and call the bank', 'seventh');
  assert.deepEqual(
    seventh.map((draft) => draft.captureMode),
    ['ai', 'ai'],
  );
  assert.deepEqual(f.used, [
    ['mine', 'America/Chicago', 'ai_capture', 'seventh'],
  ]);
  f.state.captures = 7;
  const source = 'Schedule a haircut this week';
  const eighth = await prompt(source, 'eighth');
  assert.equal(eighth.length, 1);
  assert.equal(eighth[0].captureMode, 'basic');
  assert.equal(eighth[0].source, source);
  assert.equal(requests, 1);
  assert.equal(f.used.length, 1);
});

void test('server sends a stable opaque retry key, scoped to owner, feature and task', async () => {
  const keys: string[] = [];
  for (const task of ['one', 'one', 'two']) {
    const result = await consumeFreeUse(
      {
        FT_SUPABASE_URL: 'https://example.supabase.co',
        FT_SUPABASE_SECRET_KEY: 'sb_secret_test',
      },
      'mine',
      'UTC',
      'handoff',
      task,
      async (url, init) => {
        assert.ok(url instanceof URL);
        assert.equal(
          url.pathname,
          '/rest/v1/rpc/followthrough_consume_free_use',
        );
        assert.ok(typeof init?.body === 'string');
        const body = JSON.parse(init.body) as {
          p_use_key: string;
          p_feature: string;
        };
        assert.match(body.p_use_key, /^[0-9a-f]{64}$/);
        assert.equal(body.p_feature, 'handoff');
        keys.push(body.p_use_key);
        return Response.json(true);
      },
    );
    assert.equal(result, true);
  }
  assert.equal(keys[0], keys[1]);
  assert.notEqual(keys[0], keys[2]);
});

void test('calendar sync keeps basic captures on Free out of background AI', async () => {
  const f = fixture();
  f.state.captures = 7;
  f.workspace.tasks.push(
    validation.taskInput(
      capture.basicDraft('Schedule a haircut', f.workspace),
      f.workspace,
    ),
  );
  let requests = 0;
  let published = 0;
  const { syncCalendars } = load<typeof import('../lib/calendar-sync')>(
    '../lib/calendar-sync.ts',
    {
      './calendar-store': {
        withCalendarLock: (_: string, perform: () => Promise<unknown>) =>
          perform(),
        calendarConfig: () => f.env,
        readCalendar: () => ({
          connection: {
            syncEnabled: true,
            outputProvider: 'icloud',
            icloudOutputCalendarId: 'calendar',
            selectedIcloud: [],
            selectedZoho: [],
            ignoreAllDayIcloud: [],
          },
          credentials: { icloud: {} },
        }),
        saveCalendar: async () => {},
      },
      './calendar-model': { connectedGoogleAccounts: () => [] },
      './calendar-security': {},
      './calendar-action-owner': {},
      './google-calendar': {},
      './zoho-calendar': {},
      './icloud-calendar': {
        icloudBusy: async () => [],
        reconcileIcloud: async () => ++published,
      },
      './store': {
        readWorkspace: async () => ({ workspace: f.workspace }),
        saveCalendarAvailability: async () => ({
          workspace: f.workspace,
          warnings: [],
        }),
        mutate: async () => {},
      },
      './openai-connection': { openAIConnection: () => ({ key: 'sample' }) },
      './capture': {
        aiDraft: async () => {
          requests++;
          return { steps: ['Call'] };
        },
      },
      './membership-policy': f.policy,
      './validation': validation,
    },
  );
  for (const status of ['free', 'outage', 'trial']) {
    f.state.status = status;
    await syncCalendars('mine');
    assert.equal(requests, status === 'trial' ? 1 : 0);
  }
  f.env.FT_MEMBERSHIP_ENABLED = 'false';
  await syncCalendars('mine');
  assert.equal(published, 4);
  assert.equal(requests, 2);
  assert.equal(f.used.length, 0);
});
