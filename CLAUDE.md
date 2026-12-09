# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Reference implementation showing how to integrate LoadFocus performance testing into CI/CD pipelines across 5 platforms (GitHub Actions, CircleCI, GitLab CI, Azure DevOps, Bitbucket Pipelines). Contains a sample Express.js API used as the test target.

## Commands

- `npm start` - Start the Express server on port 3000
- `npm test` - Run Jest test suite (5 API tests using Supertest)

## Architecture

- **index.js** - Express.js API with in-memory user store. Exports both `app` and `server` (server export used for test cleanup).
- **tests/api.test.js** - Jest + Supertest tests. Closes server in `afterAll` to prevent hanging.
- **tests/performance/test-script.jmx** - JMeter test plan with parameterized host/port/protocol (`${__P(host,localhost)}`, `${__P(port,3000)}`). 50 threads, 60s ramp, 5min duration.

## CI/CD Integration Pattern

Two patterns, both gating on the server-side verdict API (thresholds are configured on the test in LoadFocus, not in the pipeline):

- **GitHub Actions** (`.github/workflows/main.yml`): the published action `loadfocushq/loadtest-action@v1` (inputs: `apikey`, `testname`, `testtype` cloud|k6|jmeter, optional `teamid`). Source: `lfnew/integrations/github-action`.
- **CircleCI / GitLab / Azure / Bitbucket**: `scripts/loadfocus-gate.sh` (bash + curl + jq) against the public API under `/api/v1/{loadtests|jmetertests|k6tests}`: `POST /newtest/execute` (testrunname in query AND form body: cloud reads query, jmeter/k6 read formidable body) → `GET /` to resolve the new run id → poll `GET /state` until `finished` → `GET /verdict`, exiting non-zero on `fail` or on unevaluable configured thresholds (fail closed). Auth = `loadfocus-auth` header + optional `team-id` header.

Required secrets/variables across all platforms: `LOADFOCUS_API_KEY`, `LOADFOCUS_TEAM_ID` (team id optional). Azure secret variables must be mapped into `env:` explicitly. The public API requires a paid plan.

Do NOT reintroduce `@loadfocus/loadfocus-api-client` (legacy CLI, removed) and do NOT substitute `@loadfocus/monitoring` (monitoring-as-code CLI, not a load-test runner).

## Production Infrastructure

### Architecture

```
Client → HAProxy (SSL termination) → Node.js backend (:8065)
```

- HAProxy terminates SSL, forwards HTTP to the backend.
- HAProxy container runs on ECS: `machine-lf-haproxy:0.1.0` (ECR image).
- Node.js backend runs on ECS: `machine-lf-node:0.1.0` (ECR image), app at `/lfapp/`.
- Backend source: `/Users/bogdan/work/lfnew`.

### HAProxy Configuration

- Config location in container: `/usr/local/etc/haproxy/haproxy.cfg`
- HAProxy version: 2.0.35 with Lua support, master-worker mode (`-W`).
- Reload without restart: `docker exec <container> kill -USR2 1`
- Maintenance page: `/etc/haproxy/maintenance.html` (served via `errorfile 503`)

### Known Issues & Fixes

**502 Bad Gateway for API/CLI requests (tune.bufsize)**
- The Express backend sends very large response headers (CSP headers are several KB).
- HAProxy's default 16KB buffer cannot handle these headers → returns 502 → `errorfile 503` shows maintenance page.
- **Fix**: Add `tune.bufsize 32768` to the `global` section of `haproxy.cfg`.
- This affects ALL clients (CLI, curl, any non-cached request), not just specific User-Agents.
- ECS recreates containers from the original image on restart, so changes must be baked into the Docker image.

**Rate limiting on jmeter execute endpoint**
- `/api/v1/jmetertests/execute` has a rate limiter in `jmetertestingpublic.js`.
- Updated from 5 requests/30min to 100 requests/5min in local source (`/Users/bogdan/work/lfnew`).
- Production image may still have the old limit — redeploy needed.
