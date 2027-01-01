// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { taskDeadlineAlert } from '../lib/model';

const task = { status: 'ready', dueDate: '2026-12-31' } as const;

void test('only planner risks get a warning through the due day', () => {
  assert.equal(taskDeadlineAlert(task, '2026-12-30', false), null);
  assert.equal(taskDeadlineAlert(task, '2026-12-30', true), 'at-risk');
  assert.equal(taskDeadlineAlert(task, '2026-12-31', false), null);
  assert.equal(taskDeadlineAlert(task, '2026-12-31', true), 'at-risk');
});

void test('a missed deadline supersedes a prediction, even without a plan', () => {
  assert.equal(taskDeadlineAlert(task, '2027-01-01', true), 'overdue');
  assert.equal(taskDeadlineAlert(task, '2027-01-01', false), 'overdue');
});

void test('inactive tasks and removed deadlines ignore stale warnings', () => {
  for (const change of [
    { status: 'done' },
    { status: 'archived' },
    { deletedAt: '2027-01-01T00:00:00Z' },
    { dueDate: null },
  ] as const) {
    assert.equal(
      taskDeadlineAlert({ ...task, ...change }, '2027-01-01', true),
      null,
    );
  }
});
