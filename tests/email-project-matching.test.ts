// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { applyAction } from '../lib/actions';
import { prepareCaptureDrafts } from '../lib/capture-pipeline';
import { emailProjectContext, emailTaskSource } from '../lib/email-capture';
import {
  emailProjectAssignments,
  type EmailProjectContext,
} from '../lib/email-project-matching';
import { newAccountWorkspace } from '../lib/model';

function workspace() {
  const result = newAccountWorkspace();
  result.projects = [
    {
      id: 'meta-note',
      name: 'Meta Note',
      shortName: 'MN',
      aliases: ['metanote', 'meta-note'],
      description: '',
      color: '#ffc629',
    },
    {
      id: 'followthrough',
      name: '⚡️Followthrough',
      shortName: 'FT',
      aliases: ['followthrough'],
      description: '',
      color: '#4543d6',
    },
    {
      id: 'cory-website',
      name: 'CoryMcCabe.com',
      shortName: 'CM',
      aliases: [],
      description: '',
      color: '#4465ff',
    },
    {
      id: 'orbit',
      name: 'Orbit',
      shortName: 'Orbit',
      aliases: [],
      description: '',
      color: '#994cff',
    },
  ];
  return result;
}

const email = {
  from: 'cory@metanote.pro',
  to: ['tasks@followthrough.site'],
  subject:
    'Fwd: Action needed: The uploaded build for Meta Note: For Film & TV Crews has one or more issues.',
  text: `Cory McCabe
Founder, Designer, Developer
MetaNote.pro
Schedule a call with me → CoryMcCabe.com/call
---------- Forwarded message ----------
From: App Store Connect <no_reply@email.apple.com>
To: cory@corymccabe.com
Subject: Action needed: The uploaded build for Meta Note: For Film & TV Crews has one or more issues.

> Hello,
> We noticed one or more issues with a recent delivery for the following app:
> • Meta Note: For Film & TV Crews
> • Version 1.1
> • Build 153
> Please correct the following issues and upload a new binary to App Store Connect.
> ITMS-90062: This bundle is invalid.
> ITMS-90186: Invalid Pre-Release Train.`,
};
const context = () => emailProjectContext(email, 'tasks@followthrough.site');
const draft = (
  projectId: string | null = 'followthrough',
  title = 'Fix App Store version & upload build',
) => ({
  projectId,
  title,
  steps: ['Update the version number', 'Upload a corrected build'],
  estimateMinutes: 90,
  priority: 'high' as const,
  dueDate: '2026-10-30',
  notBefore: null,
  notes: 'App Store upload repair.',
  rationale: 'A focused build correction.',
  blockedByTaskIndexes: [],
});

function assignments(
  changes: Partial<EmailProjectContext> = {},
  selected: string | null = 'followthrough',
) {
  return emailProjectAssignments([draft(selected)], workspace().projects, {
    ...context(),
    ...changes,
  });
}

void test('Meta Note subject overrides a wrong AI choice through capture and saving, retaining the original email', async (t) => {
  const source = emailTaskSource(email);
  const state = workspace();
  t.mock.method(
    globalThis,
    'fetch',
    async (_url: unknown, init?: RequestInit) => {
      assert.equal(
        JSON.parse(JSON.parse(init?.body as string).input).request,
        source,
      );
      return Response.json({
        status: 'completed',
        output: [
          {
            content: [
              {
                type: 'output_text',
                text: JSON.stringify({
                  tasks: [
                    draft(
                      'followthrough',
                      'Fix Meta Note App Store version & upload build',
                    ),
                  ],
                }),
              },
            ],
          },
        ],
      });
    },
  );
  const [prepared] = await prepareCaptureDrafts(
    source,
    state,
    'test-key',
    undefined,
    undefined,
    { email: context() },
  );
  assert.equal(prepared.captureMode, 'ai');
  assert.equal(prepared.projectId, 'meta-note');
  assert.equal(prepared.title, 'Fix App Store version & upload build');
  const saved = applyAction(state, {
    action: 'capture_tasks',
    captureGroupId: 'capture_' + 'a'.repeat(64),
    captures: [{ captureId: 'capture_' + 'a'.repeat(64), task: prepared }],
  }).workspace.tasks[0];
  assert.equal(saved.projectId, 'meta-note');
  assert.equal(saved.source, source);
  assert.equal(saved.priority, 'high');
  assert.equal(saved.dueDate, '2026-10-30');
  assert.equal(saved.estimateMinutes, 90);
  assert.deepEqual(
    saved.steps.map((step) => step.title),
    draft().steps,
  );
});

void test('a clear subject beats other body projects and conflicting sender domains', () => {
  assert.deepEqual(
    assignments({
      from: 'cory@followthrough.site',
      body: 'Also see Orbit and CoryMcCabe.com.',
    }),
    ['meta-note'],
  );
  assert.deepEqual(assignments({}, null), ['meta-note']);
});

void test('body names and aliases beat unsupported AI without counting contact metadata as prose', () => {
  assert.deepEqual(assignments({ subject: 'Build issue' }), ['meta-note']);
  assert.deepEqual(
    assignments({
      subject: 'Build issue',
      body: 'Fix META-NOTE upload.\nTo: cory@corymccabe.com\nCoryMcCabe.com\nSchedule a call → CoryMcCabe.com/call',
      from: 'cory@followthrough.site',
    }),
    ['meta-note'],
  );
  assert.deepEqual(
    assignments({ subject: 'CoryMcCabe.com', body: 'Update the site.' }),
    ['cory-website'],
  );
});

void test('HTML email body and AI outages use the same evidence without losing basic capture labeling', async () => {
  const htmlEmail = {
    ...email,
    subject: 'Build issue',
    text: undefined,
    html: '<p>Fix the Meta Note upload.</p><p>Contact cory@corymccabe.com</p>',
  };
  const [prepared] = await prepareCaptureDrafts(
    emailTaskSource(htmlEmail),
    workspace(),
    undefined,
    undefined,
    undefined,
    {
      email: emailProjectContext(htmlEmail, 'tasks@followthrough.site'),
    },
  );
  assert.equal(prepared.projectId, 'meta-note');
  assert.equal(prepared.captureMode, 'basic');
  assert.equal(prepared.estimateProvisional, true);
});

void test('addresses only resolve competing text matches; the ingestion address never votes for Followthrough', () => {
  const ambiguous = {
    subject: 'Meta Note and Followthrough',
    body: '',
    from: 'cory@example.com',
    recipients: ['tasks@followthrough.site'],
  };
  assert.deepEqual(assignments(ambiguous, null), [null]);
  assert.deepEqual(
    assignments({ ...ambiguous, from: 'cory@metanote.pro' }, null),
    ['meta-note'],
  );
  assert.deepEqual(
    assignments(
      { ...ambiguous, body: '> To: cory@metanote.pro\n> Hello.' },
      null,
    ),
    ['meta-note'],
  );
  assert.deepEqual(
    assignments(
      {
        ...ambiguous,
        recipients: ['Tasks@Followthrough.site', 'cory@metanote.pro'],
      },
      null,
    ),
    ['meta-note'],
  );
  assert.deepEqual(
    assignments({
      subject: 'Build issue',
      body: 'Fix the upload.',
      from: 'cory@metanote.pro',
    }),
    ['followthrough'],
  );
  assert.deepEqual(
    assignments(
      {
        subject: 'Build issue',
        body: 'Fix the upload.',
        from: 'cory@metanote.pro',
      },
      null,
    ),
    [null],
  );
});

void test('ambiguous shared keywords stay unassigned and project matching uses word boundaries', () => {
  const state = workspace();
  state.projects[0].aliases.push('Shared name');
  state.projects[1].aliases.push('Shared name');
  assert.deepEqual(
    emailProjectAssignments([draft(null)], state.projects, {
      ...context(),
      subject: 'Shared name',
      body: '',
      from: 'cory@example.com',
    }),
    [null],
  );
  assert.deepEqual(
    assignments({ subject: 'Metanoteworthy news', body: '' }, null),
    [null],
  );
});

void test('more specific overlapping names win without discarding separate project mentions', () => {
  const state = workspace();
  state.projects.push({
    ...state.projects[0],
    id: 'meta-web',
    name: 'Meta Note Website',
    shortName: 'MN Web',
    aliases: [],
  });
  const input = {
    ...context(),
    body: '',
    from: 'cory@example.com',
    subject: 'Update Meta Note Website',
  };
  assert.deepEqual(emailProjectAssignments([draft()], state.projects, input), [
    'meta-web',
  ]);
  assert.deepEqual(
    emailProjectAssignments([draft(null)], state.projects, {
      ...input,
      subject: 'Meta Note Website and Meta Note',
    }),
    [null],
  );
});

void test('multi-task emails retain separate projects only when the email supports them', () => {
  const input = {
    ...context(),
    body: 'Fix Meta Note uploads and submit the Orbit timesheet.',
  };
  assert.deepEqual(
    emailProjectAssignments(
      [
        draft('followthrough', 'Fix Meta Note uploads'),
        draft('followthrough', 'Submit Orbit timesheet'),
      ],
      workspace().projects,
      input,
    ),
    ['meta-note', 'orbit'],
  );
  assert.deepEqual(
    emailProjectAssignments(
      [draft('meta-note', 'Fix uploads'), draft('orbit', 'Submit timesheet')],
      workspace().projects,
      input,
    ),
    ['meta-note', 'orbit'],
  );
  assert.deepEqual(
    emailProjectAssignments(
      [
        {
          ...draft('meta-note', 'Fix uploads'),
          notes: 'Meta Note and Orbit work.',
        },
        {
          ...draft('orbit', 'Submit timesheet'),
          notes: 'Meta Note and Orbit work.',
        },
      ],
      workspace().projects,
      input,
    ),
    ['meta-note', 'orbit'],
  );
  assert.deepEqual(
    emailProjectAssignments(
      [
        draft('followthrough', 'Fix Followthrough uploads'),
        draft('followthrough', 'Verify Followthrough build'),
      ],
      workspace().projects,
      context(),
    ),
    ['meta-note', 'meta-note'],
  );
});

void test('both task-mailbox aliases are excluded from project inference after cutover', () => {
  for (const inboundAddress of ['tasks@followthrough.site', 'tasks@followthrough.link']) {
    const input = { subject: 'Document review', body: 'Please review the attached document.', from: 'sender@example.com', recipients: ['tasks@followthrough.site', 'tasks@followthrough.link'], inboundAddress };
    assert.deepEqual(emailProjectAssignments([draft(null, 'Review document')], workspace().projects, input), [null]);
  }
});
