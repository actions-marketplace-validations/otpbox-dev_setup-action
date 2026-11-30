# OTPBox setup action

[![test](https://github.com/otpbox-dev/setup-action/actions/workflows/test.yml/badge.svg)](https://github.com/otpbox-dev/setup-action/actions/workflows/test.yml)

A GitHub Action for E2E jobs that receive real email through [OTPBox](https://otpbox.io), the disposable-inbox API for testing signup OTPs, magic links and password resets. It verifies your OTPBox API key, exports it as `OTPBOX_API_KEY` for the later steps, and reports the remaining monthly quota in the job summary.

Put it at the start of a Playwright, Cypress or Selenium job. A bad or exhausted key then fails in the first few seconds with a clear message, instead of as a confusing timeout halfway through the test suite.

It's a composite action that uses only `curl` and the `node` already on every GitHub-hosted runner. There's no `npm install` and no Docker image.

## Usage

```yaml
# .github/workflows/e2e.yml
name: E2E
on: [push]
jobs:
  e2e:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Set up OTPBox
        id: otpbox
        uses: otpbox-dev/setup-action@v1
        with:
          api-key: ${{ secrets.OTPBOX_KEY }}
          min-remaining: 20 # fail early if this run would blow the monthly quota

      - run: echo "Plan ${{ steps.otpbox.outputs.plan }}, ${{ steps.otpbox.outputs.remaining }} requests left"

      - uses: actions/setup-node@v4
        with:
          node-version: 20
      - run: npm ci
      - run: npx playwright install --with-deps chromium
      - run: npx playwright test # OTPBOX_API_KEY is already in the environment for this step
```

See [`examples/workflow.yml`](./examples/workflow.yml) for the full file, and the [OTPBox examples](https://github.com/otpbox-dev/otpbox-examples) for the tests it runs.

### 1. Get an API key

Mint a free key with no account (200 requests/month, no card):

```bash
curl -X POST https://otpbox.io/api/v1/keys/free -H 'content-type: application/json' -d '{}'
# -> { "id": "lic_...", "key": "...", "plan": "free", "quotaLimit": 200 }
```

For a team, an organization key from the [dashboard](https://otpbox.io/app) shares one pooled quota across projects.

### 2. Store it as a secret

In your repo, open **Settings → Secrets and variables → Actions → New repository secret**, and create `OTPBOX_KEY`. Never hardcode the key in the workflow file. The action also masks it in the log.

### 3. Use it in your tests

Every later step in the job has `OTPBOX_API_KEY` in its environment:

```ts
// otpbox-playwright (playwright.config.ts)
use: { otpboxApiKey: process.env.OTPBOX_API_KEY }

// otpbox-sdk
const client = new OTPBox({ apiKey: process.env.OTPBOX_API_KEY! });
```

```python
# otpbox (Python) reads OTPBOX_API_KEY on its own
client = OtpBox()
```

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `api-key` | yes | - | Your OTPBox API key. Pass it from a secret. |
| `base-url` | no | `https://otpbox.io` | API origin override, for a local or self-hosted OTPBox deployment. |
| `min-remaining` | no | *(unset)* | Fail the job if `quota-limit - used` is below this number. Leave it unset to skip the check. Keys with no fixed quota skip it automatically. |

## Outputs

| Output | Description |
|---|---|
| `plan` | `free`, `api_5k_monthly` (Pro), or `enterprise`. |
| `used` | Requests used so far this billing cycle. |
| `quota-limit` | Requests allowed this cycle, or `unlimited`. |
| `remaining` | Requests remaining this cycle, or `unlimited`. |

## What it does

1. Masks the key in the log (`::add-mask::`) before anything else touches it.
2. Calls `GET /api/v1/usage` with it.
3. On success, writes `OTPBOX_API_KEY` to `$GITHUB_ENV`, sets the outputs, and adds a small table to the job summary.
4. On `401`/`402` (bad, expired or inactive key), `403` (missing scope) or `429` (quota used up), fails the step with a specific message.
5. If `min-remaining` is set and the remaining quota is below it, fails the step too.

### Failure messages

| Status | Example message |
|---|---|
| 401 / 402 | `the API key was rejected (HTTP 401 invalid_key). Check the secret's value, or mint a fresh key with curl -X POST https://otpbox.io/api/v1/keys/free -d '{}' and update the secret.` |
| 403 | `this key is missing a required scope (HTTP 403 insufficient_scope, required: inbox:read). GET /api/v1/usage is not scope-gated on the real API - double check the base-url input.` |
| 429 | `this key's monthly request quota is exhausted (HTTP 429 quota_exceeded, 200/200 used). Wait for the next billing cycle, or upgrade at https://otpbox.io/pricing.` |
| below `min-remaining` | `remaining quota (4) is below the min-remaining threshold (10). Used 196/200 this period (2026-09).` |

### Against a local or self-hosted server

```yaml
- uses: otpbox-dev/setup-action@v1
  with:
    api-key: ${{ secrets.OTPBOX_KEY }}
    base-url: http://127.0.0.1:8787
```

## Versioning

`@v1` always points at the latest `1.x` release. Pin an exact tag (`@v1.0.0`) or a commit SHA if you prefer.

## Development

- `action.yml` is a `composite` action with one `run:` step.
- `scripts/verify.sh` (bash) masks the key, calls `curl`, writes `OTPBOX_API_KEY` to `$GITHUB_ENV`, and hands the HTTP status and body to `report.mjs`.
- `scripts/report.mjs` (plain Node, no dependencies, no `jq`) parses the response, computes the remaining quota, writes the outputs and summary, and decides pass or fail.

`test/mock-server.mjs` is a tiny Node HTTP server that stands in for `GET /api/v1/usage`. `test/run-local-tests.sh` drives `scripts/verify.sh` against it end to end, with no API key or network access:

```bash
bash test/run-local-tests.sh
```

It covers success, 401, 403, 429, a low quota that trips `min-remaining`, a quota above it, an unlimited plan (which skips the check), and an empty `api-key`. CI runs the same script on every push ([`.github/workflows/test.yml`](./.github/workflows/test.yml)).

## License

MIT
