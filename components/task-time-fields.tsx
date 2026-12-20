// Created by Cory McCabe
'use client';

import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { NativeSelect } from '@/components/ui/native-select';
import type { Block, Task } from '@/lib/model';
import {
  MAX_TASK_MINUTES,
  minutesLabel,
  needsTimeConfirmation,
  previewTaskTime,
  taskDurationOptions,
  type TimeDraft,
} from '@/lib/task-duration';

export function TaskTimeFields({
  task,
  blocks,
  draft,
  onChange,
  open,
  canComplete,
  onComplete,
}: {
  task: Task;
  blocks: Block[];
  draft: TimeDraft;
  onChange: (draft: TimeDraft) => void;
  open: boolean;
  canComplete: boolean;
  onComplete: () => void;
}) {
  const time = previewTaskTime(task, draft);
  const logging = draft.logging;
  // The planner sends the active and upcoming blocks in chronological order.
  const session = blocks.find((b) => b.taskId === task.id);
  const minutes =
    session && (Date.parse(session.end) - Date.parse(session.start)) / 60000;
  const exhausted = open && time.exhausted;
  const options = taskDurationOptions(
    task.estimateMinutes,
    draft.estimate,
    time.estimate,
  );

  return (
    <div className="field">
      <div className="field-row items-end">
        <label className="field" htmlFor="task-total">
          <span>Estimated total</span>
          <NativeSelect
            id="task-total"
            aria-label="Estimated total"
            value={time.estimate}
            onChange={(event) =>
              onChange({
                ...draft,
                estimate: Number(event.target.value),
                left: '',
              })
            }
          >
            {options.map((value) => (
              <option value={value} key={value}>
                {minutesLabel(value)}
              </option>
            ))}
          </NativeSelect>
        </label>
        {task.status !== 'done' && task.status !== 'archived' && (
          <Button
            type="button"
            variant="outline"
            className="min-h-[42px]"
            aria-expanded={logging}
            onClick={() =>
              onChange({ ...draft, logging: !logging, worked: '', left: '' })
            }
          >
            {logging ? 'Cancel log' : 'Log work'}
          </Button>
        )}
      </div>
      {task.estimateProvisional && (
        <small>Temporary estimate. Choose a total to confirm it.</small>
      )}
      {logging && (
        <label className="field" htmlFor="task-worked">
          <span>Minutes worked</span>
          <Input
            id="task-worked"
            aria-label="Minutes worked"
            inputMode="numeric"
            placeholder="Enter minutes"
            value={draft.worked}
            onChange={(event) =>
              onChange({ ...draft, worked: event.target.value })
            }
          />
        </label>
      )}
      {logging &&
        minutes != null &&
        Number.isInteger(minutes) &&
        minutes > 0 && (
          <Button
            type="button"
            size="sm"
            variant="outline"
            className="self-start"
            onClick={() => onChange({ ...draft, worked: String(minutes) })}
          >
            Use {minutesLabel(minutes)} session
          </Button>
        )}
      {time.needsConfirmation && (
        <small>
          Previously {minutesLabel(task.estimateMinutes)} total and{' '}
          {minutesLabel(task.remainingMinutes)} left. Confirm how much time is
          left for the new total.
        </small>
      )}
      {(logging ||
        time.needsConfirmation ||
        exhausted ||
        draft.left !== '') && (
        <label className="field" htmlFor="task-left">
          <span>
            {exhausted ? 'How much longer? (minutes)' : 'Minutes left'}
          </span>
          <Input
            id="task-left"
            aria-label="Minutes left"
            inputMode="numeric"
            placeholder={
              time.projected && time.projected > 0
                ? `Automatic (${time.projected})`
                : 'Enter minutes'
            }
            value={draft.left}
            onChange={(event) =>
              onChange({ ...draft, left: event.target.value })
            }
          />
        </label>
      )}
      <div aria-live="polite" className="field">
        {time.invalid ? (
          <small>
            Use whole minutes from 1 to {MAX_TASK_MINUTES.toLocaleString()} and
            keep the total within this range.
          </small>
        ) : exhausted && time.remaining !== null && time.remaining <= 0 ? (
          <>
            <small>
              All estimated time is used. Enter more time or finish the task.
            </small>
            <Button
              type="button"
              variant="outline"
              disabled={!canComplete}
              onClick={onComplete}
            >
              Complete task
            </Button>
          </>
        ) : (
          (time.logged > 0 ||
            needsTimeConfirmation(task) ||
            time.estimate !== task.estimateMinutes) && (
            <small>
              {time.logged > 0 && `${minutesLabel(time.logged)} logged`}
              {time.logged > 0 && time.remaining !== null && open && ' · '}
              {time.remaining !== null &&
                open &&
                `${minutesLabel(time.remaining)} left`}
            </small>
          )
        )}
      </div>
    </div>
  );
}
