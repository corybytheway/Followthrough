// Created by Cory McCabe
import type { Task, Workspace } from './model';
import { captureDependencyIndexes } from './capture-dependencies';
import { emailCaptureTasks, updateEmailTask } from './email-task-reconciliation';
import { plan } from './scheduler';
import { recordTaskBehavior, eligibleTask, normalizedAction } from './suggestion-engine';
import {
  InputError,
  integer,
  isAssistantOnlyPatch,
  object,
  projectInput,
  settingsInput,
  taskInput,
  text,
} from './validation';

function taskValuesMatch(left: unknown, right: unknown) {
  return JSON.stringify(left ?? null) === JSON.stringify(right ?? null);
}

function canRebaseTaskEdit(
  task: Task,
  patch: Record<string, unknown>,
  baseline: Record<string, unknown>,
  edited: string[],
) {
  if (task.deletedAt || task.status === 'archived') return false;
  // Changing these together can alter task behavior even with no exact
  // field overlap. Require the baseline for the entire group.
  const related = [
    ['estimateMinutes', 'remainingMinutes', 'loggedMinutes', 'estimateProvisional', 'splitPreference', 'splittable'],
    ['dueDate', 'notBefore'],
    ['status', 'blockers'],
  ];
  const compared = new Set([...edited, 'status']);
  for (const group of related)
    if (group.some((key) => edited.includes(key)))
      for (const key of group) compared.add(key);

  return [...compared].every((key) => {
    const current = task[key as keyof Task];
    if (key === 'loggedMinutes' && current === undefined && !Object.hasOwn(baseline, key))
      return true;
    return (Object.hasOwn(baseline, key) && taskValuesMatch(current, baseline[key])) ||
      (Object.hasOwn(patch, key) && taskValuesMatch(current, patch[key]));
  });
}

export function applyAction(
  workspace: Workspace,
  raw: unknown,
  at = Date.now(),
): { workspace: Workspace; result: Record<string, unknown> } {
  const v = object(raw),
    w = structuredClone(workspace),
    now = new Date(at).toISOString();
  let result: Record<string, unknown> = {};
  switch (v.action) {
    case 'delete_task': {
      const task = w.tasks.find((t) => t.id === v.id);
      if (!task) throw new InputError('Task not found.');
      if (
        v.expectedUpdatedAt !== undefined &&
        v.expectedUpdatedAt !== task.updatedAt
      )
        throw Object.assign(
          new InputError('This task changed. Review it before deleting.'),
          { status: 409 },
        );
      if (!task.deletedAt) {
        task.statusBeforeDelete = task.status;
        task.status = 'archived';
        task.deletedAt = now;
        task.updatedAt = now;
        w.blocks = w.blocks.filter((block) => block.taskId !== task.id);
      }
      result = { task };
      break;
    }
    case 'restore_task': {
      const task = w.tasks.find((t) => t.id === v.id);
      if (!task) throw new InputError('Task not found.');
      if (task.deletedAt) {
        task.status = task.statusBeforeDelete || 'ready';
        delete task.deletedAt;
        delete task.statusBeforeDelete;
        task.updatedAt = now;
      }
      result = { task };
      break;
    }
    case 'capture_task': {
      const id = text(v.captureId, 'Capture ID', 72, true);
      if (!/^capture_[a-f0-9]{64}$/.test(id))
        throw new InputError('Provide a valid capture ID.');
      const existing = w.tasks.find((task) => task.id === id);
      if (existing) {
        result = { task: existing, duplicate: true };
        break;
      }
      if (w.tasks.length >= 1000)
        throw new InputError(
          'Your workspace is full. Free space before capturing more tasks.',
        );
      const task = taskInput(v.task, w);
      task.id = id;
      w.tasks.push(task);
      result = { task };
      break;
    }
    case 'capture_email_tasks':
    case 'capture_tasks': {
      const email = v.action === 'capture_email_tasks';
      const groupId = text(v.captureGroupId, 'Capture group ID', 72, true);
      if (!/^capture_[a-f0-9]{64}$/.test(groupId))
        throw new InputError('Provide a valid capture group ID.');
      if (
        !Array.isArray(v.captures) ||
        v.captures.length < 1 ||
        v.captures.length > 20
      )
        throw new InputError('Capture between 1 and 20 tasks at a time.');
      const captures = v.captures.map((raw, index) => {
        const capture = object(raw),
          id = text(capture.captureId, `Capture ID ${index + 1}`, 72, true);
        if (!/^capture_[a-f0-9]{64}$/.test(id))
          throw new InputError('Provide a valid capture ID.');
        return { id, task: capture.task };
      });
      if (new Set(captures.map(({ id }) => id)).size !== captures.length)
        throw new InputError('Each captured task needs a unique ID.');
      const existing = email ? emailCaptureTasks(w.tasks, groupId) : w.tasks
        .filter(
          (task) => task.captureGroupId === groupId || task.id === groupId,
        )
        .sort((a, b) => (a.captureIndex || 0) - (b.captureIndex || 0));
      if (existing.length) {
        result = { tasks: existing, duplicate: true, ...(email ? { updatedTaskIds: existing.filter((task) => task.emailUpdates?.some((update) => update.captureGroupId === groupId)).map((task) => task.id) } : {}) };
        break;
      }
      const newCount = captures.filter((capture) => !email || !object(capture.task).existingTaskId).length;
      if (w.tasks.length + newCount > 1000)
        throw new InputError(
          'Your workspace is too full for every task in this request. Free space and try again.',
        );
      if (captures.some(({ id }) => w.tasks.some((task) => task.id === id)))
        throw new InputError('A captured task ID is already in use.');
      const dependencies = captureDependencyIndexes(
        captures.map((capture) => capture.task),
      );
      const updates = new Map<string, typeof w.tasks[number]>();
      const captured = captures.map((capture, index) => {
        const targetId = email ? object(capture.task).existingTaskId : null;
        if (targetId != null) {
          const existing = updates.get(String(targetId)) || w.tasks.find((task) => task.id === targetId);
          if (!existing)
            throw Object.assign(new InputError('The matching email task no longer exists.'), { status: 409 });
          const task = updateEmailTask(existing, capture.task, w, groupId, index);
          updates.set(task.id, task);
          return task;
        }
        const task = taskInput(capture.task, w);
        task.id = capture.id;
        task.captureGroupId = groupId;
        task.captureIndex = index;
        return task;
      });
      const tasks = captured.map((task) => updates.get(task.id) || task);
      // Check the same workspace that the revision-guarded mutation will save.
      // Capture group replay above remains idempotent even if titles now overlap.
      if (tasks.some((task) => !updates.has(task.id) && task.provenance?.suggestionId && w.tasks.some((existing) =>
        !existing.deletedAt && !['done', 'archived'].includes(existing.status) &&
        existing.projectId === task.projectId &&
        normalizedAction(existing.title) === normalizedAction(task.title)
      ))) throw Object.assign(new InputError(
        'One of these tasks is already in your plan. Refresh suggestions.',
      ), { status: 409 });
      // Resolve draft-local references only after every durable ID exists.
      tasks.forEach((task, index) => {
        task.blockers = [
          ...new Set([
            ...task.blockers,
            ...dependencies[index].map((dependency) => tasks[dependency].id).filter((id) => id !== task.id),
          ]),
        ];
      });
      const unique = [...new Map(tasks.map((task) => [task.id, task])).values()];
      const groupWorkspace = { ...w, tasks: [...w.tasks.filter((task) => !updates.has(task.id)), ...unique] };
      const validated = unique.map((task) =>
        taskInput({ blockers: task.blockers }, groupWorkspace, task),
      );
      const byId = new Map(validated.map((task) => [task.id, task]));
      w.tasks = w.tasks.map((task) => byId.get(task.id) || task);
      w.tasks.push(...validated.filter((task) => !updates.has(task.id)));
      result = { tasks: validated, ...(email ? { updatedTaskIds: [...updates.keys()] } : {}) };
      break;
    }
    case 'create_task': {
      if (w.tasks.length >= 1000)
        throw new InputError(
          'This workspace has reached its 1,000-task capacity. Export your data before starting a new workspace.',
        );
      const task = taskInput(v.task, w);
      w.tasks.push(task);
      result = { task };
      break;
    }
    case 'split_for_deadline': {
      const i = w.tasks.findIndex((t) => t.id === v.id);
      const task = w.tasks[i];
      // A calendar refresh or an offline retry can make a displayed offer stale.
      const splitApplied = Boolean(task && task.updatedAt === v.expectedUpdatedAt &&
        plan(w, at).warnings.some((warning) => warning.taskId === task.id && warning.splitActionLabel));
      if (splitApplied)
        w.tasks[i] = taskInput({ splitPreference: 'allow' }, w, task);
      result = { splitApplied };
      break;
    }
    case 'update_task': {
      const i = w.tasks.findIndex((t) => t.id === v.id);
      if (i < 0) throw new InputError('Task not found.');
      const task = w.tasks[i];
      const update = object(v.task);
      const baseline = update.expectedFields === undefined ? undefined : object(update.expectedFields);
      const edited = Object.keys(update).filter((key) => key !== 'expectedUpdatedAt' && key !== 'expectedFields');
      const alreadyApplied = baseline && !task.deletedAt && task.status !== 'archived' &&
        edited.every((key) => taskValuesMatch(task[key as keyof Task], update[key]));
      if (alreadyApplied) {
        result = { task };
        break;
      }
      if (
        update.expectedUpdatedAt !== undefined &&
        update.expectedUpdatedAt !== task.updatedAt &&
        !(baseline && canRebaseTaskEdit(task, update, baseline, edited))
      )
        throw Object.assign(
          new InputError(
            'This task changed while you were editing it. Close and reopen the task to review the latest version.',
          ),
          { status: 409, code: 'task_edit_conflict' },
        );
      w.tasks[i] = taskInput(update, w, task);
      if ((w.tasks[i].loggedMinutes ?? 0) > (task.loggedMinutes ?? 0))
        w.blocks = w.blocks.filter((block) => block.taskId !== task.id);
      recordTaskBehavior(
        workspace.tasks[i],
        w.tasks[i],
        now,
        w.settings.timeZone,
        workspace.tasks[i].blockers.some(
          (id) => !w.tasks.some((t) => t.id === id && t.status === 'done'),
        ),
      );
      result = { task: w.tasks[i] };
      break;
    }
    case 'complete_task': {
      const i = w.tasks.findIndex((t) => t.id === v.id);
      if (i < 0) throw new InputError('Task not found.');
      w.tasks[i] = taskInput({ status: 'done' }, w, w.tasks[i]);
      result = { task: w.tasks[i] };
      break;
    }
    case 'log_progress': {
      const i = w.tasks.findIndex((t) => t.id === v.id);
      if (i < 0) throw new InputError('Task not found.');
      const t = w.tasks[i];
      if (t.status === 'done' || t.status === 'archived')
        throw new InputError('Reopen this task before logging progress.');
      const minutes = integer(
        v.minutes,
        'Minutes worked',
        1,
        t.remainingMinutes,
      );
      const updated = taskInput({ loggedMinutes: (t.loggedMinutes ?? 0) + minutes }, w, t);
      updated.behavior = { ...t.behavior, lastProgressAt: now };
      updated.updatedAt = now;
      w.tasks[i] = updated;
      w.blocks = w.blocks.filter((b) => b.taskId !== t.id);
      result = { task: updated };
      break;
    }
    case 'create_project': {
      if (w.projects.length >= 100)
        throw new InputError('Use up to 100 projects.');
      const project = projectInput(v.project, w);
      w.projects.push(project);
      result = { project };
      break;
    }
    case 'update_project': {
      const i = w.projects.findIndex((p) => p.id === v.id);
      if (i < 0) throw new InputError('Project not found.');
      if (v.expectedProject !== undefined) {
        const expected = object(v.expectedProject),
          current = w.projects[i];
        const fields = [
          'name',
          'shortName',
          'description',
          'color',
          'aliases',
        ] as const;
        if (
          fields.some(
            (field) =>
              JSON.stringify(expected[field] ?? null) !==
              JSON.stringify(current[field] ?? null),
          )
        )
          throw Object.assign(
            new InputError('This project changed. Review it before saving.'),
            { status: 409 },
          );
      }
      w.projects[i] = projectInput(v.project, w, w.projects[i]);
      result = { project: w.projects[i] };
      break;
    }
    case 'delete_project': {
      const id = text(v.id, 'Project ID', 100, true);
      const project = w.projects.find((p) => p.id === id);
      if (!project) {
        result = { removed: false };
        break;
      }
      if (v.expectedProject !== undefined) {
        const expected = object(v.expectedProject);
        const fields = [
          'name',
          'shortName',
          'description',
          'color',
          'aliases',
        ] as const;
        if (
          fields.some(
            (field) =>
              JSON.stringify(expected[field] ?? null) !==
              JSON.stringify(project[field] ?? null),
          )
        )
          throw Object.assign(
            new InputError('This project changed. Review it before deleting.'),
            { status: 409 },
          );
      }
      w.projects = w.projects.filter((p) => p.id !== id);
      for (const task of w.tasks) {
        if (task.projectId === id) {
          task.projectId = null;
          task.updatedAt = now;
        }
      }
      result = { removed: true };
      break;
    }
    case 'update_settings': {
      const patch = object(v.settings);
      w.settings = settingsInput(patch, w.settings);
      if (!isAssistantOnlyPatch(patch)) w.blocks = [];
      result = { settings: w.settings };
      break;
    }
    case 'add_busy_time': {
      if (w.busy.length >= 2000)
        throw new InputError('Remove old busy times before adding more.');
      const event = object(v.event),
        start = text(event.start, 'Start', 40, true),
        end = text(event.end, 'End', 40, true);
      if (
        !/Z$|[+-]\d{2}:\d{2}$/.test(start) ||
        !Number.isFinite(Date.parse(start)) ||
        !Number.isFinite(Date.parse(end)) ||
        Date.parse(end) <= Date.parse(start)
      )
        throw new InputError(
          'Use a valid start and end with a time zone, with end after start.',
        );
      const busy = {
        id: crypto.randomUUID(),
        title: text(event.title, 'Busy time name', 200, true),
        start: new Date(start).toISOString(),
        end: new Date(end).toISOString(),
        source: 'manual' as const,
      };
      w.busy.push(busy);
      result = { event: busy };
      break;
    }
    case 'remove_busy_time': {
      if (!w.busy.some((e) => e.id === v.id && e.source === 'manual'))
        throw new InputError('Busy time not found.');
      w.busy = w.busy.filter((e) => e.id !== v.id);
      result = { removed: true };
      break;
    }
    case 'replan':
      w.blocks = w.blocks.filter(
        (b) =>
          Date.parse(b.start) <= Date.now() && Date.parse(b.end) > Date.now(),
      );
      result = { replanned: true };
      break;
    default:
      throw new InputError('Choose a supported Followthrough action.');
  }
  for (const task of w.tasks) {
    const before = workspace.tasks.find((t) => t.id === task.id);
    if (before && !eligibleTask(before, workspace) && eligibleTask(task, w)) {
      task.behavior = { ...task.behavior, readySince: now, deferredAt: [] };
    }
  }
  return { workspace: w, result };
}
