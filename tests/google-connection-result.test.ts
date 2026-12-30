// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { googleConnectionResult } from '../lib/google-connection-result';

void test('stale Gmail redirects are consumed without suggesting the user connect again', () => {
  for (const value of ['connected', 'failed', 'access_denied']) {
    const url = new URL(`https://example.test/?gmail=${value}&task=abc#detail`);
    assert.equal(googleConnectionResult(url), null);
    assert.equal(url.search, '?task=abc');
    assert.equal(url.hash, '#detail');
    assert.equal(googleConnectionResult(url), null);
  }
});

void test('Calendar OAuth retains existing messages and takes precedence if both parameters are present', () => {
  assert.match(googleConnectionResult(new URL('https://example.test/?calendar=connected'))!.message, /Select the calendars/);
  assert.match(googleConnectionResult(new URL('https://example.test/?calendar=failed'))!.message, /Google connection was not completed/);
  const url = new URL('https://example.test/?calendar=connected&gmail=failed');
  assert.equal(googleConnectionResult(url)!.connected, true);
  assert.equal(url.search, '');
});
