// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { expandedCaldavBusy } from '../lib/caldav-events';

const event = (uid: string, ...properties: string[]) =>
  ['BEGIN:VEVENT', `UID:${uid}`, ...properties, 'END:VEVENT'].join('\r\n');
const calendar = (...events: string[]) =>
  ['BEGIN:VCALENDAR', 'VERSION:2.0', ...events, 'END:VCALENDAR'].join('\r\n');
const periods = (busy: Awaited<ReturnType<typeof expandedCaldavBusy>>) =>
  busy.map(({ start, end }) => [start, end]).sort();
const november = [
  '2026-11-01T00:00:00Z',
  '2026-12-01T00:00:00Z',
  'America/Chicago',
] as const;

void test('unexpanded Apple and Zoho rules keep the local start across DST and honor a UTC UNTIL', async () => {
  const data = calendar(
    event(
      'weekly',
      'DTSTART;TZID=America/New_York:20261026T090000',
      'DTEND;TZID=America/New_York:20261026T100000',
      'RRULE:FREQ=WEEKLY;UNTIL=20261116T135959Z',
    ),
  );
  for (const provider of ['icloud', 'zoho'] as const) {
    const busy = await expandedCaldavBusy(
      data,
      'availability',
      '2026-10-26T00:00:00Z',
      november[1],
      november[2],
      false,
      provider,
    );
    assert.deepEqual(periods(busy), [
      ['2026-10-26T13:00:00.000Z', '2026-10-26T14:00:00.000Z'],
      ['2026-11-02T14:00:00.000Z', '2026-11-02T15:00:00.000Z'],
      ['2026-11-09T14:00:00.000Z', '2026-11-09T15:00:00.000Z'],
    ]);
    assert.ok(busy.every(({ source }) => source === provider));
  }
});

void test('a daylight-saving gap does not abort sync or consume a recurrence count', async () => {
  const data = calendar(
    event(
      'weekly',
      'DTSTART;TZID=America/New_York:20270307T023000',
      'DURATION:PT30M',
      'RRULE:FREQ=WEEKLY;COUNT=3',
    ),
  );
  const end = '2027-04-04T00:00:00Z';
  const zone = 'America/New_York';
  const expected = [
    ['2027-03-07T07:30:00.000Z', '2027-03-07T08:00:00.000Z'],
    ['2027-03-21T06:30:00.000Z', '2027-03-21T07:00:00.000Z'],
    ['2027-03-28T06:30:00.000Z', '2027-03-28T07:00:00.000Z'],
  ];
  const acrossGap = await expandedCaldavBusy(
    data,
    'availability',
    '2027-03-07T00:00:00Z',
    end,
    zone,
  );
  assert.deepEqual(periods(acrossGap), expected);
  const afterGap = await expandedCaldavBusy(
    data,
    'availability',
    '2027-03-20T00:00:00Z',
    end,
    zone,
  );
  assert.deepEqual(periods(afterGap), expected.slice(1));
});

void test('excluded, cancelled, free and moved instances do not block their original times', async () => {
  const data = calendar(
    event(
      'daily',
      'DTSTART;TZID=America/Chicago:20261101T120000',
      'DURATION:PT30M',
      'RRULE:FREQ=DAILY;COUNT=8',
      'EXDATE;TZID=America/Chicago:20261102T120000',
    ),
    event('daily', 'RECURRENCE-ID:20261103T180000Z', 'STATUS:CANCELLED'),
    event('daily', 'RECURRENCE-ID:20261104T180000Z', 'TRANSP:TRANSPARENT'),
    event(
      'daily',
      'RECURRENCE-ID:20261105T180000Z',
      'DTSTART:20270101T180000Z',
      'DURATION:PT30M',
    ),
    event(
      'daily',
      'RECURRENCE-ID:20261108T180000Z',
      'DTSTART:20261106T170000Z',
      'DURATION:PT45M',
    ),
    event(
      'other',
      'RECURRENCE-ID:20261107T180000Z',
      'DTSTART:20261107T010000Z',
      'DURATION:PT15M',
    ),
  );
  assert.deepEqual(
    periods(await expandedCaldavBusy(data, 'availability', ...november)),
    [
      ['2026-11-01T18:00:00.000Z', '2026-11-01T18:30:00.000Z'],
      ['2026-11-06T17:00:00.000Z', '2026-11-06T17:45:00.000Z'],
      ['2026-11-06T18:00:00.000Z', '2026-11-06T18:30:00.000Z'],
      ['2026-11-07T01:00:00.000Z', '2026-11-07T01:15:00.000Z'],
      ['2026-11-07T18:00:00.000Z', '2026-11-07T18:30:00.000Z'],
    ],
  );
});

void test('additional recurrence dates include DTSTART and can override the duration of a duplicate rule date', async () => {
  const data = calendar(
    event(
      'additional-dates',
      'DTSTART:20261101T110000Z',
      'DURATION:PT15M',
      'RDATE:20261102T110000Z',
    ),
    event(
      'different-duration',
      'DTSTART:20261103T110000Z',
      'DTEND:20261103T120000Z',
      'RRULE:FREQ=DAILY;COUNT=3',
      'RDATE;VALUE=PERIOD:20261104T110000Z/20261104T130000Z,20261105T110000Z/PT30M',
    ),
  );
  assert.deepEqual(
    periods(await expandedCaldavBusy(data, 'availability', ...november)),
    [
      ['2026-11-01T11:00:00.000Z', '2026-11-01T11:15:00.000Z'],
      ['2026-11-02T11:00:00.000Z', '2026-11-02T11:15:00.000Z'],
      ['2026-11-03T11:00:00.000Z', '2026-11-03T12:00:00.000Z'],
      ['2026-11-04T11:00:00.000Z', '2026-11-04T13:00:00.000Z'],
      ['2026-11-05T11:00:00.000Z', '2026-11-05T11:30:00.000Z'],
    ],
  );
});

void test('a copied recurrence rule on a detached instance does not generate a second series', async () => {
  const data = calendar(
    event(
      'series',
      'DTSTART:20261102T090000Z',
      'RRULE:FREQ=DAILY;COUNT=2',
      'DURATION:PT1H',
    ),
    event(
      'series',
      'RECURRENCE-ID:20261103T090000Z',
      'DTSTART:20261103T120000Z',
      'RRULE:FREQ=DAILY;COUNT=2',
      'DURATION:PT1H',
    ),
  );
  assert.deepEqual(
    periods(await expandedCaldavBusy(data, 'availability', ...november)),
    [
      ['2026-11-02T09:00:00.000Z', '2026-11-02T10:00:00.000Z'],
      ['2026-11-03T12:00:00.000Z', '2026-11-03T13:00:00.000Z'],
    ],
  );
});

void test('legacy exclusion rules are applied without dropping the rest of the series', async () => {
  const data = calendar(
    event(
      'series',
      'DTSTART:20261101T090000Z',
      'DURATION:PT1H',
      'RRULE:FREQ=DAILY;COUNT=5',
      'EXRULE:FREQ=DAILY;INTERVAL=2;COUNT=3',
    ),
  );
  assert.deepEqual(
    periods(await expandedCaldavBusy(data, 'availability', ...november)),
    [
      ['2026-11-02T09:00:00.000Z', '2026-11-02T10:00:00.000Z'],
      ['2026-11-04T09:00:00.000Z', '2026-11-04T10:00:00.000Z'],
    ],
  );
});

void test('a change to this and future instances can move the last instance into the window', async () => {
  const data = calendar(
    event(
      'shifted',
      'DTSTART;TZID=America/New_York:20261025T090000',
      'DURATION:PT1H',
      'RRULE:FREQ=WEEKLY;COUNT=4',
    ),
    event(
      'shifted',
      'RECURRENCE-ID;RANGE=THISANDFUTURE:20261101T140000Z',
      'DTSTART;TZID=America/New_York:20261031T090000',
      'DURATION:PT2H',
    ),
    event(
      'shifted',
      'RECURRENCE-ID;TZID=America/New_York:20261108T090000',
      'DTSTART:20261109T100000Z',
      'DURATION:PT30M',
    ),
  );
  const busy = await expandedCaldavBusy(
    data,
    'availability',
    '2026-10-25T00:00:00Z',
    '2026-11-15T00:00:00Z',
    'America/Chicago',
  );
  assert.deepEqual(periods(busy), [
    ['2026-10-25T13:00:00.000Z', '2026-10-25T14:00:00.000Z'],
    ['2026-10-31T13:00:00.000Z', '2026-10-31T15:00:00.000Z'],
    ['2026-11-09T10:00:00.000Z', '2026-11-09T10:30:00.000Z'],
    ['2026-11-14T14:00:00.000Z', '2026-11-14T16:00:00.000Z'],
  ]);
});

void test('a range edit that moves an occurrence into a daylight-saving gap preserves the rest of the series', async () => {
  const data = calendar(
    event(
      'weekly',
      'DTSTART;TZID=America/New_York:20270228T090000',
      'DURATION:PT30M',
      'RRULE:FREQ=WEEKLY;COUNT=4',
    ),
    event(
      'weekly',
      'RECURRENCE-ID;TZID=America/New_York;RANGE=THISANDFUTURE:20270307T090000',
      'DTSTART;TZID=America/New_York:20270307T023000',
      'DURATION:PT30M',
    ),
  );
  const busy = await expandedCaldavBusy(
    data,
    'availability',
    '2027-02-28T00:00:00Z',
    '2027-04-04T00:00:00Z',
    'America/New_York',
  );
  assert.deepEqual(periods(busy), [
    ['2027-02-28T14:00:00.000Z', '2027-02-28T14:30:00.000Z'],
    ['2027-03-07T07:30:00.000Z', '2027-03-07T08:00:00.000Z'],
    ['2027-03-21T06:30:00.000Z', '2027-03-21T07:00:00.000Z'],
  ]);
});

void test('ignoring all-day events retains every timed occurrence after a range edit', async () => {
  const data = calendar(
    event('weekly', 'DTSTART;VALUE=DATE:20261102', 'RRULE:FREQ=WEEKLY;COUNT=4'),
    event(
      'weekly',
      'RECURRENCE-ID;VALUE=DATE;RANGE=THISANDFUTURE:20261109',
      'DTSTART;TZID=America/Chicago:20261109T100000',
      'DURATION:PT45M',
    ),
  );
  const busy = await expandedCaldavBusy(
    data,
    'availability',
    ...november,
    true,
  );
  assert.deepEqual(periods(busy), [
    ['2026-11-09T16:00:00.000Z', '2026-11-09T16:45:00.000Z'],
    ['2026-11-16T16:00:00.000Z', '2026-11-16T16:45:00.000Z'],
    ['2026-11-23T16:00:00.000Z', '2026-11-23T16:45:00.000Z'],
  ]);
});

void test('old daily and date-only series stay within the window and respect all-day filtering', async () => {
  const data = calendar(
    event(
      'daily',
      'DTSTART:20000101T170000Z',
      'DURATION:PT30M',
      'RRULE:FREQ=DAILY',
    ),
    event('all-day', 'DTSTART;VALUE=DATE:20261031', 'RRULE:FREQ=DAILY;COUNT=3'),
  );
  const window = [
    '2026-11-01T05:00:00Z',
    '2026-11-03T05:00:00Z',
    'America/Chicago',
  ] as const;
  assert.deepEqual(
    periods(await expandedCaldavBusy(data, 'availability', ...window)),
    [
      ['2026-11-01T05:00:00.000Z', '2026-11-02T06:00:00.000Z'],
      ['2026-11-01T17:00:00.000Z', '2026-11-01T17:30:00.000Z'],
      ['2026-11-02T06:00:00.000Z', '2026-11-03T06:00:00.000Z'],
      ['2026-11-02T17:00:00.000Z', '2026-11-02T17:30:00.000Z'],
    ],
  );
  const timed = await expandedCaldavBusy(data, 'availability', ...window, true);
  assert.deepEqual(
    timed.map(({ start }) => start),
    ['2026-11-01T17:00:00.000Z', '2026-11-02T17:00:00.000Z'],
  );
});

void test('recurrence expansion limits work even before the first matching occurrence', async () => {
  const data = calendar(
    event(
      'minute',
      'DTSTART:19000101T000000Z',
      'DURATION:PT1M',
      'RRULE:FREQ=MINUTELY',
    ),
  );
  await assert.rejects(
    expandedCaldavBusy(data, 'availability', ...november),
    /too many occurrences/,
  );
});
