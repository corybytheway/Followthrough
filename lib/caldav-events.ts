// Created by Cory McCabe
import ICAL from 'ical.js';
import type { BusyEvent } from './model';
import { hash } from './calendar-security';
import { InputError } from './validation';

const dayMs = 86_400_000;
const maxRecurrenceIterations = 50_000;
const unresolvedLocalTime =
  'An CalDAV event has an ambiguous local time. Sync stopped.';

function wallTimestamp(value: ICAL.Time) {
  return Date.UTC(
    value.year,
    value.month - 1,
    value.day,
    value.hour,
    value.minute,
    value.second,
  );
}

// CalDAV can use an offset label without a VTIMEZONE, such as GMT-0500.
function fixedOffset(timeZone: string) {
  const match = /^(?:GMT|UTC)([+-])(\d{2}):?(\d{2})$/i.exec(timeZone);
  if (!match) return;
  const hours = Number(match[2]),
    minutes = Number(match[3]);
  if (hours < 24 && minutes < 60)
    return (match[1] === '-' ? -1 : 1) * (hours * 60 + minutes) * 60_000;
}

function wallTimestampAt(
  value: number,
  timeZone: string,
  formatters: Map<string, Intl.DateTimeFormat>,
) {
  const offset = fixedOffset(timeZone);
  if (offset !== undefined) return value + offset;
  let formatter = formatters.get(timeZone);
  if (!formatter) {
    try {
      formatter = new Intl.DateTimeFormat('en-CA', {
        timeZone,
        year: 'numeric',
        month: '2-digit',
        day: '2-digit',
        hour: '2-digit',
        minute: '2-digit',
        second: '2-digit',
        hourCycle: 'h23',
      });
    } catch {
      throw new InputError(
        `A CalDAV event uses an unrecognized time zone ${JSON.stringify(timeZone.slice(0, 120))}. Sync stopped.`,
      );
    }
    formatters.set(timeZone, formatter);
  }
  const parts = formatter.formatToParts(value);
  const get = (key: string) =>
    Number(parts.find((part) => part.type === key)!.value);
  return Date.UTC(
    get('year'),
    get('month') - 1,
    get('day'),
    get('hour'),
    get('minute'),
    get('second'),
  );
}

// Floating times and all-day events use the configured calendar/workspace zone,
// never the timezone of the Worker host. Absolute/embedded VTIMEZONE values use ICAL.
// IANA TZIDs without an embedded definition are resolved by the runtime's Intl data.
function resolveCalendarInstant(
  value: ICAL.Time,
  timeZone: string,
  formatters: Map<string, Intl.DateTimeFormat>,
): number | null {
  if (!value.isDate && value.zone.tzid !== 'floating')
    return value.toUnixTime() * 1000;
  const target = wallTimestamp(value);
  const offset = fixedOffset(timeZone);
  if (offset !== undefined) return target - offset;
  let result = target;
  let previous: number | undefined;
  for (let i = 0; i < 4; i++) {
    const delta = target - wallTimestampAt(result, timeZone, formatters);
    if (!delta) return result;
    const next = result + delta;
    // In a clock gap the two offsets put the local time on opposite sides of the transition.
    if (next === previous) return null;
    previous = result;
    result = next;
  }
  throw new InputError(unresolvedLocalTime);
}

export function calendarInstant(
  value: ICAL.Time,
  timeZone: string,
  formatters = new Map<string, Intl.DateTimeFormat>(),
): number {
  const instant = resolveCalendarInstant(value, timeZone, formatters);
  if (instant === null) throw new InputError(unresolvedLocalTime);
  return instant;
}

function eventIsBusy(event: ICAL.Event, ownMarker?: string) {
  const component = event.component;
  return (
    component.getFirstPropertyValue('status') !== 'CANCELLED' &&
    component.getFirstPropertyValue('transp') !== 'TRANSPARENT' &&
    !(
      ownMarker &&
      component.getFirstPropertyValue('x-followthrough-owner') === ownMarker &&
      /^ft[a-f0-9]{64}@followthrough$/.test(event.uid)
    )
  );
}

function eventStartProperty(event: ICAL.Event) {
  const property = event.component.getFirstProperty('dtstart');
  if (!property)
    throw new InputError('A CalDAV event has no start time. Sync stopped.');
  return property;
}

type ReadInstant = (value: ICAL.Time, property: ICAL.Property) => number;
type OccurrenceEnd = (
  value: ICAL.Time,
  property: ICAL.Property,
  from: number,
) => number;

function recurrenceEnd(event: ICAL.Event, instant: ReadInstant): OccurrenceEnd {
  const endProperty = event.component.getFirstProperty('dtend');
  if (endProperty && !event.startDate.isDate) {
    const duration =
      instant(event.endDate, endProperty) -
      instant(event.startDate, eventStartProperty(event));
    return (_value, _property, from) => from + duration;
  }
  // Date-only events and the day/week portion of DURATION follow the local
  // calendar across clock changes. Hours, minutes and seconds are elapsed time.
  const duration = event.duration;
  const sign = duration.isNegative ? -1 : 1;
  const days = sign * (7 * duration.weeks + duration.days);
  const remainingMs = duration.toSeconds() * 1000 - days * dayMs;
  return (value, property, from) => {
    if (!days) return from + remainingMs;
    const end = value.clone();
    end.day += days;
    return instant(end, property) + remainingMs;
  };
}

type FutureChange = {
  anchor: number;
  replacement: {
    start: ICAL.Time;
    property: ICAL.Property;
    shiftMs: number;
    end: OccurrenceEnd;
  } | null;
};

export async function expandedCaldavBusy(
  data: string,
  calendarId: string,
  start: string,
  end: string,
  timeZone: string,
  ignoreAllDay = false,
  provider: 'icloud' | 'zoho' = 'icloud',
  ownMarker?: string,
): Promise<BusyEvent[]> {
  if (data.length > 2_000_000)
    throw new InputError(
      'An CalDAV calendar response is too large to sync safely.',
    );
  const startMs = Date.parse(start),
    endMs = Date.parse(end);
  const root = new ICAL.Component(ICAL.parse(data));
  const events = root
    .getAllSubcomponents('vevent')
    .map((component) => new ICAL.Event(component, { exceptions: [] }));
  const exceptions = new Map<string, ICAL.Event[]>();
  for (const event of events) {
    if (!event.isRecurrenceException()) continue;
    const entries = exceptions.get(event.uid) ?? [];
    entries.push(event);
    exceptions.set(event.uid, entries);
  }

  const formatters = new Map<string, Intl.DateTimeFormat>();
  const zone = (value: ICAL.Time, property: ICAL.Property) => {
    const tzid = property.getParameter('tzid');
    return !value.isDate && typeof tzid === 'string' ? tzid : timeZone;
  };
  const instant: ReadInstant = (value, property) =>
    calendarInstant(value, zone(value, property), formatters);
  const generatedStart = (value: ICAL.Time, property: ICAL.Property) =>
    resolveCalendarInstant(value, zone(value, property), formatters);
  const blocksTime = (event: ICAL.Event) =>
    eventIsBusy(event, ownMarker) && !(ignoreAllDay && event.startDate?.isDate);
  const periods: { uid: string; from: number; to: number }[] = [];
  const add = (uid: string, from: number, to: number) => {
    if (!Number.isFinite(from) || !Number.isFinite(to) || to < from)
      throw new InputError('CalDAV returned an invalid event time.');
    if (to <= from || from >= endMs || to <= startMs) return;
    periods.push({ uid, from, to });
    if (periods.length > 2000)
      throw new InputError(
        'This CalDAV calendar has too many busy periods to sync safely.',
      );
  };

  // CalDAV normally returns separate instances. Some servers return the full
  // series instead. Expand it before the scheduler uses this availability.
  let iterations = 0;
  for (const event of events) {
    const component = event.component;
    const recurring =
      !event.isRecurrenceException() &&
      (event.isRecurring() || component.hasProperty('exrule'));
    const originalBlocksTime = blocksTime(event);
    const overrides = recurring ? (exceptions.get(event.uid) ?? []) : [];
    // A range edit can make later occurrences busy even when the original is all-day.
    if (
      !originalBlocksTime &&
      !overrides.some(
        (override) => override.modifiesFuture() && blocksTime(override),
      )
    )
      continue;
    const startProperty = eventStartProperty(event);
    if (!recurring) {
      // Some responses copy recurrence properties onto detached instances.
      // Their RECURRENCE-ID still identifies a single occurrence.
      add(
        event.uid,
        instant(event.startDate, startProperty),
        instant(
          event.endDate,
          component.getFirstProperty('dtend') || startProperty,
        ),
      );
      continue;
    }
    const excluded = new Set<number>();
    for (const property of component.getAllProperties('exdate'))
      for (const value of property.getValues() as ICAL.Time[])
        excluded.add(instant(value, property));

    const future: FutureChange[] = [];
    const masterWallTime = (at: number) =>
      !event.startDate.isDate && event.startDate.zone.tzid !== 'floating'
        ? wallTimestamp(
            ICAL.Time.fromJSDate(new Date(at), true).convertToZone(
              event.startDate.zone,
            ),
          )
        : wallTimestampAt(at, zone(event.startDate, startProperty), formatters);
    for (const override of overrides) {
      const property = override.component.getFirstProperty('recurrence-id')!;
      const anchor = instant(override.recurrenceId, property);
      excluded.add(anchor); // Detached occurrences are read independently.
      if (!override.modifiesFuture()) continue;
      let replacement: FutureChange['replacement'] = null;
      if (blocksTime(override)) {
        const overrideProperty = eventStartProperty(override);
        replacement = {
          start: override.startDate,
          property: overrideProperty,
          shiftMs: wallTimestamp(override.startDate) - masterWallTime(anchor),
          end: recurrenceEnd(override, instant),
        };
      }
      future.push({ anchor, replacement });
    }
    future.sort((a, b) => a.anchor - b.anchor);
    // A range edit may move an originally later instance into this window.
    // Allow for up to two days' difference between the original and new UTC offsets.
    const maximumAdvance = future.reduce(
      (advance, { replacement }) =>
        replacement
          ? Math.max(advance, 2 * dayMs - replacement.shiftMs)
          : advance,
      0,
    );
    const visitRule = (
      property: ICAL.Property,
      visit: (value: ICAL.Time, original: number) => void,
    ) => {
      const rule = (property.getFirstValue() as ICAL.Recur).clone();
      const until = rule.until ? instant(rule.until, startProperty) : Infinity;
      // The iterator also counts nonexistent local times. Count the valid ones here.
      const count = rule.count || Infinity;
      rule.count = null;
      if (
        rule.until &&
        event.startDate.zone.tzid === 'floating' &&
        rule.until.zone.tzid !== 'floating'
      ) {
        // Give ICAL the local clock it needs to compare DTSTART with a UTC UNTIL.
        rule.until = ICAL.Time.fromJSDate(
          new Date(masterWallTime(until)),
          true,
        );
        rule.until.zone = ICAL.Timezone.localTimezone;
      }
      const iterator = rule.iterator(event.startDate);
      let validOccurrences = 0;
      for (let value = iterator.next(); value; value = iterator.next()) {
        if (++iterations > maxRecurrenceIterations)
          throw new InputError(
            'A repeating CalDAV event has too many occurrences to sync safely.',
          );
        const original = generatedStart(value, startProperty);
        if (original === null) continue;
        if (original >= endMs + maximumAdvance || original > until) break;
        visit(value, original);
        if (++validOccurrences >= count) break;
      }
    };
    for (const property of component.getAllProperties('exrule'))
      visitRule(property, (_value, original) => excluded.add(original));

    const masterEnd = originalBlocksTime ? recurrenceEnd(event, instant) : null;
    const seen = new Set<number>();
    const addOccurrence = (
      value: ICAL.Time,
      property: ICAL.Property,
      original: number,
      period?: ICAL.Period,
    ) => {
      if (excluded.has(original) || seen.has(original)) return;
      seen.add(original);
      const change = future.findLast(({ anchor }) => anchor < original);
      if (change) {
        const replacement = change.replacement;
        if (!replacement) return;
        const moved = replacement.start.clone();
        const movedWall = masterWallTime(original) + replacement.shiftMs;
        moved.second += (movedWall - wallTimestamp(replacement.start)) / 1000;
        const from = generatedStart(moved, replacement.property);
        if (from === null) return;
        add(
          event.uid,
          from,
          replacement.end(moved, replacement.property, from),
        );
      } else if (masterEnd) {
        add(
          event.uid,
          original,
          period
            ? instant(period.getEnd(), property)
            : masterEnd(value, property, original),
        );
      }
    };

    // RDATE may supply a custom duration for an occurrence also in the rule.
    // Visit those periods before simple dates, DTSTART, and generated instances.
    const dates: { value: ICAL.Time; property: ICAL.Property }[] = [];
    for (const property of component.getAllProperties('rdate')) {
      for (const value of property.getValues() as (ICAL.Time | ICAL.Period)[]) {
        if (value instanceof ICAL.Period) {
          addOccurrence(
            value.start,
            property,
            instant(value.start, property),
            value,
          );
        } else {
          dates.push({ value, property });
        }
      }
    }
    for (const { value, property } of dates)
      addOccurrence(value, property, instant(value, property));
    addOccurrence(
      event.startDate,
      startProperty,
      instant(event.startDate, startProperty),
    );
    for (const property of component.getAllProperties('rrule'))
      visitRule(property, (value, original) =>
        addOccurrence(value, startProperty, original),
      );
  }
  const busy: BusyEvent[] = [];
  for (const { uid, from, to } of periods) {
    busy.push({
      id: provider + '-' + (await hash(calendarId + uid + from + to)),
      title: provider === 'zoho' ? 'Busy · Zoho' : 'Busy · iCloud',
      start: new Date(from).toISOString(),
      end: new Date(to).toISOString(),
      source: provider,
    });
  }
  return busy;
}
