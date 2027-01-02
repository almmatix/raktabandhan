import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { codeFrom } from '../src/lib/code.ts';

test('only six digits count as a code', () => {
  assert.equal(codeFrom('#012345'), '012345');
  for (const bad of ['', '#', '#12345', '#1234567', '#12 345', '#<b>123', '012345']) assert.equal(codeFrom(bad), undefined, bad);
});

test('the sign-in email links to this page', () => {
  assert.match(readFileSync('../functions/src/otp.ts', 'utf8'), /href="https:\/\/raktabandhan\.com\/code#\$\{code\}"/);
});
