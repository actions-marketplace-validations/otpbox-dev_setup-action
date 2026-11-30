#!/usr/bin/env node
// Parses the GET /api/v1/usage response verify.sh fetched, writes step outputs and a step
// summary, and fails the step with a friendly message on 401/402/403/429 or a low-quota
// threshold. Kept as plain Node (no dependencies) since jq isn't guaranteed on every runner
// image but Node is.

import { appendFileSync, readFileSync } from 'node:fs';

const [, , statusArg, bodyFile, minRemainingArg] = process.argv;
const status = Number(statusArg);
const minRemaining = minRemainingArg && minRemainingArg.trim() !== '' ? Number(minRemainingArg) : null;

function fail(message) {
  console.log(`::error::otpbox/setup: ${message}`);
  process.exit(1);
}

if (!Number.isFinite(status)) {
  fail(`got an unexpected response with no usable HTTP status (${JSON.stringify(statusArg)}).`);
}

let raw = '{}';
try {
  raw = readFileSync(bodyFile, 'utf8') || '{}';
} catch {
  // Treat an unreadable body file as an empty response - the status code still drives the outcome.
}
let body = {};
try {
  const parsed = JSON.parse(raw);
  if (parsed && typeof parsed === 'object') body = parsed;
} catch {
  // Non-JSON body (e.g. an HTML error page from a proxy) - fall through with body = {}.
}

if (status === 401 || status === 402) {
  const code = body.error ?? 'invalid_key';
  fail(
    `the API key was rejected (HTTP ${status} ${code}). Check the secret's value, or mint a fresh key with ` +
      `curl -X POST ${'https://otpbox.io'}/api/v1/keys/free -d '{}' and update the secret.`,
  );
}
if (status === 403) {
  fail(
    `this key is missing a required scope (HTTP 403 insufficient_scope${body.required ? `, required: ${body.required}` : ''}). ` +
      'GET /api/v1/usage is not scope-gated on the real API - double check the base-url input.',
  );
}
if (status === 429) {
  const usedText = typeof body.used === 'number' ? body.used : '?';
  const limitText = typeof body.limit === 'number' ? body.limit : '?';
  fail(
    `this key's monthly request quota is exhausted (HTTP 429 ${body.error ?? 'quota_exceeded'}, ${usedText}/${limitText} used). ` +
      'Wait for the next billing cycle, or upgrade at https://otpbox.io/pricing.',
  );
}
if (status < 200 || status >= 300) {
  fail(`GET /api/v1/usage returned HTTP ${status} (${body.error ?? 'unknown_error'}).`);
}

const plan = typeof body.plan === 'string' ? body.plan : 'unknown';
const used = typeof body.used === 'number' ? body.used : null;
const quotaLimit = body.quotaLimit === null || body.quotaLimit === undefined ? null : Number(body.quotaLimit);
const remaining = used !== null && quotaLimit !== null && Number.isFinite(quotaLimit) ? Math.max(quotaLimit - used, 0) : null;
const period = typeof body.period === 'string' ? body.period : '';
const pooled = Boolean(body.pooled);

const limitText = quotaLimit === null || !Number.isFinite(quotaLimit) ? 'unlimited' : String(quotaLimit);
const remainingText = remaining === null ? 'unlimited' : String(remaining);

function setOutput(name, value) {
  const outFile = process.env.GITHUB_OUTPUT;
  if (!outFile) return; // not running under actions/runner (e.g. local test) - just skip
  appendFileSync(outFile, `${name}=${value}\n`);
}
setOutput('plan', plan);
setOutput('used', used === null ? '' : String(used));
setOutput('quota-limit', limitText);
setOutput('remaining', remainingText);

const summary = [
  '### OTPBox key verified',
  '',
  '| Plan | Used | Limit | Remaining | Period | Pooled |',
  '|---|---|---|---|---|---|',
  `| ${plan} | ${used ?? '?'} | ${limitText} | ${remainingText} | ${period || '?'} | ${pooled ? 'yes' : 'no'} |`,
  '',
];
const summaryFile = process.env.GITHUB_STEP_SUMMARY;
if (summaryFile) {
  appendFileSync(summaryFile, summary.join('\n') + '\n');
}

console.log(`otpbox/setup: key verified. Plan ${plan}, ${used ?? '?'}/${limitText} requests used this period (${remainingText} remaining).`);

if (minRemaining !== null) {
  if (!Number.isFinite(minRemaining)) {
    fail(`the min-remaining input (${JSON.stringify(minRemainingArg)}) is not a number.`);
  }
  if (remaining === null) {
    console.log(`otpbox/setup: min-remaining=${minRemaining} was set, but this key has no fixed quota (unlimited) - skipping the check.`);
  } else if (remaining < minRemaining) {
    fail(
      `remaining quota (${remaining}) is below the min-remaining threshold (${minRemaining}). Used ${used ?? '?'}/${limitText} this period (${period || '?'}).`,
    );
  }
}
