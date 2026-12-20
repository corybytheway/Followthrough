// Created by Cory McCabe
import assert from 'node:assert/strict';
import test from 'node:test';
import { applyAction } from '../lib/actions';
import { addMoreTimeMutation } from '../lib/calendar-actions';
import { initialWorkspace, type Workspace } from '../lib/model';
import { plan } from '../lib/scheduler';
import { previewTaskTime } from '../lib/task-duration';
import { taskInput } from '../lib/validation';

const now = Date.parse('2026-12-22T17:45:00Z');
function example() {
  const w = initialWorkspace();
  w.settings.maxBlockMinutes = 120;
  w.settings.breakMinutes = 0;
  w.busy.push({
    id: 'busy',
    title: 'Meeting',
    source: 'manual',
    start: '2026-12-22T19:30:00Z',
    end: '2026-12-23T01:00:00Z',
  });
  w.tasks.push(
    taskInput(
      {
        title: 'Write proposal',
        estimateMinutes: 120,
        steps: [{ title: 'Draft', done: true }, 'Review'],
      },
      w,
    ),
  );
  w.blocks = plan(w, now).blocks;
  return w;
}
function edit(w: Workspace, task: Record<string, unknown>) {
  return applyAction(w, { action: 'update_task', id: w.tasks[0].id, task }, now)
    .workspace;
}
function scheduled(w: Workspace, at = now) {
  return plan(w, at).blocks.map(
    (b) => (Date.parse(b.end) - Date.parse(b.start)) / 60000,
  );
}

void test('an estimate correction replaces the calendar budget without recording progress', () => {
  const w = example();
  assert.deepEqual(scheduled(w), [105, 15]);
  const revised = edit(w, { estimateMinutes: 60 });
  assert.equal(revised.tasks[0].remainingMinutes, 60);
  assert.equal(revised.tasks[0].splittable, false);
  assert.equal(revised.tasks[0].behavior?.lastProgressAt, undefined);
  assert.deepEqual(scheduled(revised), [60]);
  assert.deepEqual(revised.tasks[0].steps, w.tasks[0].steps);
  const paired = edit(w, { estimateMinutes: 60, remainingMinutes: 60 });
  assert.equal(paired.tasks[0].behavior?.lastProgressAt, undefined);
  const full = edit(w, { estimateMinutes: 60, remainingMinutes: 120 });
  assert.equal(full.tasks[0].remainingMinutes, 60);
  assert.equal(
    edit(revised, { estimateMinutes: 180 }).tasks[0].remainingMinutes,
    180,
  );
});

void test('logs and total edits preserve the actual minutes across both update paths', () => {
  const w = example();
  const partial = applyAction(
    w,
    { action: 'log_progress', id: w.tasks[0].id, minutes: 30 },
    now - 60000,
  ).workspace;
  assert.equal(partial.tasks[0].loggedMinutes, 30);
  const revised = edit(partial, { estimateMinutes: 60 });
  assert.equal(revised.tasks[0].remainingMinutes, 30);
  assert.deepEqual(scheduled(revised), [30]);
  assert.equal(
    revised.tasks[0].behavior?.lastProgressAt,
    partial.tasks[0].behavior?.lastProgressAt,
  );
  assert.equal(
    edit(partial, { estimateMinutes: 180 }).tasks[0].remainingMinutes,
    150,
  );
  const longer = edit(partial, { remainingMinutes: 60 }).tasks[0];
  assert.deepEqual(
    [longer.estimateMinutes, longer.remainingMinutes, longer.loggedMinutes],
    [90, 60, 30],
  );
  const logged = edit(revised, { loggedMinutes: 40 });
  assert.equal(logged.tasks[0].remainingMinutes, 20);
  assert.equal(
    logged.tasks[0].behavior?.lastProgressAt,
    new Date(now).toISOString(),
  );
  assert.deepEqual(logged.blocks, []);
  assert.deepEqual(logged.tasks[0].steps, w.tasks[0].steps);
  const extended = applyAction(
    logged,
    addMoreTimeMutation(logged.tasks[0]),
    now,
  ).workspace.tasks[0];
  assert.deepEqual(
    [
      extended.estimateMinutes,
      extended.remainingMinutes,
      extended.loggedMinutes,
    ],
    [120, 80, 40],
  );
});

void test('only a confirmed log consumes minutes, regardless of session count or order', () => {
  const w = example();
  assert.deepEqual(scheduled(w, now + 106 * 60000), [30, 90]);
  assert.equal(w.tasks[0].remainingMinutes, 120);
  for (const minutes of [15, 40, 105]) {
    const changed = edit(w, { loggedMinutes: minutes });
    assert.deepEqual(scheduled(changed), [120 - minutes]);
    assert.equal(changed.tasks[0].status, 'ready');
  }
  const checked = edit(w, {
    steps: w.tasks[0].steps.map((s) => ({ ...s, done: true })),
  });
  assert.equal(checked.tasks[0].remainingMinutes, 120);
  assert.ok(checked.tasks[0].behavior?.lastProgressAt);
});

void test('old mismatched times survive until the user confirms a remainder', () => {
  for (const left of [45, 150]) {
    const w = example();
    const old = w.tasks[0];
    delete old.loggedMinutes;
    old.remainingMinutes = left;
    const renamed = edit(w, { title: 'Renamed' }).tasks[0];
    assert.equal(renamed.remainingMinutes, left);
    assert.equal(renamed.loggedMinutes, undefined);
    assert.throws(() => edit(w, { estimateMinutes: 60 }), /confirm.*left/i);
    const corrected = edit(w, { estimateMinutes: 60, remainingMinutes: 45 })
      .tasks[0];
    assert.equal(corrected.remainingMinutes, 45);
    assert.equal(corrected.loggedMinutes, undefined);
    assert.equal(corrected.behavior?.lastProgressAt, undefined);
    const log = edit(w, { loggedMinutes: 10 }).tasks[0];
    assert.equal(log.remainingMinutes, left - 10);
    assert.equal(log.loggedMinutes, 10);
    const extended = applyAction(w, addMoreTimeMutation(old), now).workspace
      .tasks[0];
    assert.equal(extended.remainingMinutes, left + 120);
    assert.equal(extended.loggedMinutes, undefined);
  }
});

void test('using all the time requires an explicit finish or more time, never an automatic completion', () => {
  const partial = edit(example(), { loggedMinutes: 105 });
  assert.throws(() => edit(partial, { estimateMinutes: 60 }), /complete/i);
  assert.throws(() => edit(partial, { loggedMinutes: 120 }), /complete/i);
  assert.throws(() => edit(partial, { loggedMinutes: 95 }));
  assert.throws(() => edit(partial, { loggedMinutes: 106.5 }));
  assert.throws(() => edit(partial, { remainingMinutes: 60000 }));
  assert.throws(() =>
    edit(partial, { estimateMinutes: 60, remainingMinutes: 60 }),
  );
  const extra = edit(partial, { estimateMinutes: 150, loggedMinutes: 120 });
  assert.equal(extra.tasks[0].remainingMinutes, 30);
  const done = edit(partial, { loggedMinutes: 120, status: 'done' });
  assert.equal(done.tasks[0].remainingMinutes, 0);
  assert.deepEqual(scheduled(done), []);
  assert.throws(() => edit(done, { status: 'ready' }), /left/i);
  const reopened = edit(done, { status: 'ready', estimateMinutes: 150 });
  assert.equal(reopened.tasks[0].remainingMinutes, 30);
  assert.deepEqual(scheduled(reopened), [30]);
});

void test('the editor previews the saved plan for fresh, partially logged and older tasks', () => {
  const w = example();
  const task = w.tasks[0];
  const draft = { estimate: 60, logging: true, worked: '30', left: '' };
  const partial = previewTaskTime(task, draft);
  assert.equal(partial.remaining, 30);
  assert.equal(partial.logged, 30);
  assert.equal(partial.confirmedLeft, undefined);
  const adjusted = previewTaskTime(task, { ...draft, left: '60' });
  assert.equal(adjusted.estimate, 90);
  assert.equal(adjusted.remaining, 60);
  assert.equal(adjusted.logged, 30);
  assert.equal(
    previewTaskTime(task, { ...draft, worked: '60' }).exhausted,
    true,
  );
  for (const value of ['0', '-2', '2.5', '2e2', '60001', ' ']) {
    assert.equal(
      previewTaskTime(task, { ...draft, worked: value }).invalid,
      true,
    );
    assert.equal(
      previewTaskTime(task, { ...draft, left: value }).invalid,
      true,
    );
  }
  const old = { ...task, remainingMinutes: 45 };
  const legacyDraft = { ...draft, worked: '' };
  assert.equal(previewTaskTime(old, legacyDraft).remaining, null);
  const answer = previewTaskTime(old, { ...legacyDraft, left: '45' });
  assert.equal(answer.logged, 0);
  assert.equal(answer.confirmedLeft, 45);
  assert.equal(
    previewTaskTime(old, { ...legacyDraft, estimate: 120 }).remaining,
    45,
  );
});
