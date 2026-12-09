# LoadFocus CI/CD Integration Examples

Sample Node.js project showing how to gate a CI/CD pipeline on a [LoadFocus](https://loadfocus.com) load test across 5 CI platforms. Each pipeline builds and tests the app, runs a saved LoadFocus load test, and fails the build if the test breaches its pass/fail thresholds.

## Project Structure

- `index.js` - Simple Express.js API with CRUD operations
- `tests/api.test.js` - Unit tests for the API endpoints
- `tests/performance/test-script.jmx` - JMeter test plan (upload it to LoadFocus when creating your saved test)
- `scripts/loadfocus-gate.sh` - curl-based load test gate used by the non-GitHub pipelines
- `.github/workflows/main.yml` - GitHub Actions workflow (uses the official action)
- `.circleci/config.yml` - CircleCI configuration
- `.gitlab-ci.yml` - GitLab CI/CD configuration
- `azure-pipelines.yml` - Azure DevOps pipeline configuration
- `bitbucket-pipelines.yml` - Bitbucket Pipelines configuration

## API Endpoints

The sample API includes the following endpoints:

- `GET /` - Welcome message
- `GET /api/users` - Get all users
- `GET /api/users/:id` - Get user by ID
- `POST /api/users` - Create a new user

## Local Development

Requires Node.js 16 or higher.

```bash
npm install
npm start   # server on port 3000
npm test    # unit tests
```

## How the load test gate works

All pipelines follow the same pattern:

1. The load test already exists in your LoadFocus account (created and saved in the UI, e.g. from `tests/performance/test-script.jmx`). Pass/fail thresholds (max P95/P99 response time, max error rate, min throughput) are configured on the test itself, in the UI or via the thresholds API. The gate logic lives with the test, not in your pipeline.
2. The pipeline triggers a new run of that test, polls until the run finishes, then reads the server-side verdict:

   ```
   GET /api/v1/{loadtests|jmetertests|k6tests}/verdict?testrunname=<name>&testrunid=<id>
   Header: loadfocus-auth: <api key>   (optional: team-id: <team>)
   ```

   Use `loadtests` for cloud tests, `jmetertests` for JMeter, `k6tests` for k6.
3. The job exits non-zero when the verdict is `fail`, or when thresholds are configured but could not be evaluated (fail closed). A `none` verdict (no thresholds configured) does not fail the build.

## GitHub Actions: use the official action

GitHub pipelines should use [`loadfocushq/loadtest-action@v1`](https://github.com/loadfocushq/loadtest-action), which wraps the trigger/poll/verdict flow:

```yaml
- name: Load test gate
  uses: loadfocushq/loadtest-action@v1
  with:
    apikey: ${{ secrets.LOADFOCUS_API_KEY }}
    testname: "MyTestName"
    testtype: jmeter       # cloud | k6 | jmeter
    # teamid: "..."        # optional, defaults to the key's default team
```

See `.github/workflows/main.yml` for the full workflow.

## Other CI platforms: curl the public API

CircleCI, GitLab, Azure DevOps, and Bitbucket run `scripts/loadfocus-gate.sh`, a small bash script (curl + jq) that calls the same public API:

- `POST /api/v1/<type>/newtest/execute` to trigger the saved test
- `GET /api/v1/<type>/` to resolve the new run id
- `GET /api/v1/<type>/state` to poll until the run finishes
- `GET /api/v1/<type>/verdict` to read the pass/fail verdict

Configure it with environment variables:

| Variable | Required | Description |
| --- | --- | --- |
| `LOADFOCUS_API_KEY` | yes | API key, sent as the `loadfocus-auth` header |
| `LOADFOCUS_TEST_NAME` | yes | Name of the saved test to run |
| `LOADFOCUS_TEAM_ID` | no | Team id, sent as the `team-id` header |
| `LOADFOCUS_TEST_TYPE` | no | `loadtests`, `jmetertests` (default), or `k6tests` |
| `LOADFOCUS_TIMEOUT` | no | Max seconds to wait for the run (default 1800) |

Example (any CI with bash, curl, and jq):

```bash
LOADFOCUS_TEST_NAME="MyTestName" LOADFOCUS_TEST_TYPE="jmetertests" bash scripts/loadfocus-gate.sh
```

## Required secrets

Set these in each platform's native secret store:

- `LOADFOCUS_API_KEY` - your LoadFocus API key
- `LOADFOCUS_TEAM_ID` - your LoadFocus team ID (optional, defaults to the key's default team)

Where to put them:

- **GitHub Actions**: repository secrets (Settings > Secrets and variables > Actions)
- **CircleCI**: a context named `loadfocus-context` (or project environment variables)
- **GitLab**: CI/CD variables, masked (Settings > CI/CD > Variables)
- **Azure DevOps**: secret pipeline variables or a variable group, mapped into `env:` on the step
- **Bitbucket**: secured repository variables (Repository settings > Repository variables)

## Setting thresholds from a pipeline (optional)

Thresholds normally live in the LoadFocus UI, but you can manage them as code:

```bash
curl -X PUT https://loadfocus.com/api/v1/jmetertests/thresholds \
  -H "loadfocus-auth: $LOADFOCUS_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"testrunname":"MyTestName","p95Ms":750,"errorRatePct":1,"minRps":50}'
```

Fields: `testrunname` (required), `p95Ms`, `p99Ms`, `errorRatePct`, `minRps`. The `/verdict` gate evaluates whatever is stored.

## License

MIT
