#!/usr/bin/env node
// A tiny mock of GET /api/v1/usage for local testing of scripts/verify.sh + report.mjs,
// without touching the real OTPBox API. Started/stopped by test/run-local-tests.mjs.
//
// Usage: node mock-server.mjs <port> <mode>
//   mode: ok | ok-low-quota | unauthorized | forbidden | quota-exceeded | unreachable-body
//
// Every mode expects `Authorization: Bearer good-key` except "unauthorized", which rejects
// every key.

import { createServer } from 'node:http';

const port = Number(process.argv[2] ?? 0);
const mode = process.argv[3] ?? 'ok';

const RESPONSES = {
  ok: { status: 200, body: { plan: 'free', quotaLimit: 200, used: 12, period: '2026-09', status: 'active', pooled: false } },
  'ok-low-quota': { status: 200, body: { plan: 'free', quotaLimit: 200, used: 196, period: '2026-09', status: 'active', pooled: false } },
  'ok-unlimited': { status: 200, body: { plan: 'enterprise', quotaLimit: null, used: 50000, period: '2026-09', status: 'active', pooled: true } },
  unauthorized: { status: 401, body: { error: 'invalid_key' } },
  forbidden: { status: 403, body: { error: 'insufficient_scope', required: 'inbox:read' } },
  'quota-exceeded': { status: 429, body: { error: 'quota_exceeded', used: 200, limit: 200 } },
  'bad-json': { status: 200, body: null }, // sends invalid JSON, see below
};

const server = createServer((req, res) => {
  const auth = req.headers['authorization'] ?? '';
  if (mode !== 'unauthorized' && auth !== 'Bearer good-key') {
    res.writeHead(401, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: 'invalid_key' }));
    return;
  }
  const entry = RESPONSES[mode];
  if (!entry) {
    res.writeHead(500, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: `unknown mock mode ${mode}` }));
    return;
  }
  res.writeHead(entry.status, { 'content-type': 'application/json' });
  res.end(mode === 'bad-json' ? '{not json' : JSON.stringify(entry.body));
});

server.listen(port, '127.0.0.1', () => {
  const address = server.address();
  // Printed so the launching script can read back the assigned port when port=0.
  console.log(`MOCK_LISTENING ${address.port}`);
});

process.on('SIGTERM', () => server.close());
