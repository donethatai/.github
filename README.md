# donethatai/.github

Shared GitHub configuration for the donethatai organization, also used by the repos of the
heychristoph account.

Every shared workflow runs from `main`: organization rulesets reference the branch, not a
commit, and outside repos call `@main`. A change merged here applies everywhere at once, with
nothing to bump. Change them here through a pull request.

| Workflow | Status | What blocks the merge |
| --- | --- | --- |
| `ai-review.yml` | `AI review` | Codex has not reviewed the head, or its comments are unresolved |
| `secrets.yml` | `secrets` | gitleaks finds a secret in the pull request's commits |
| `sast.yml` | `sast` | Opengrep finds a new high-severity security issue |
| `deps.yml` | `deps` | the pull request adds a dependency with a known vulnerability |

Each file's top comment says how it works. Old findings don't block `sast` and `deps`: they
only compare the pull request with its merge base. Vulnerabilities in existing dependencies are
Dependabot alerts' job, which also record when each was fixed.

## AI review gate

In short: Codex on the ChatGPT plan reviews first. When the plan reaches its usage limit, or
Codex doesn't start within 5 minutes or finish within 20, Codex CLI reviews with the org API
key instead and posts its findings as review comments. Findings from either block the merge
until their conversations are resolved.

### Setup

1. This repo is public, so every repo, in the organization or not, public or private, can run
   the workflows. If it is ever made private again, outside repos and public repos lose them.
2. Organization secret `OPENAI_API_KEY`, available to every repo the ruleset covers. Without
   it, the gate only waits for Codex on the plan.
3. Organization ruleset "AI review" (id 25007847): target the default branch of the covered
   repos, rule "Require workflows to pass before merging" with this repo,
   `.github/workflows/ai-review.yml`, ref `main`.
4. In each covered repo: keep `AI review` in the required status checks, and delete the
   repo's own `.github/workflows/ai-review.yml`.

All repos in SOC 2 scope are in the ruleset: donethat-trust, donethat-firebase,
donethat-webapp, donethat-website, donethat-wxt, donethat-zapier, donethat-n8n and
donethat-electron. None keeps its own copy; donethat-trust's `scripts/check-shared-workflows.sh`
lists any that does. Keep the Probo control "AI code review on every pull request" in step with
the gate.

## Secret scan, SAST and dependency scan

1. Organization ruleset "Secret scan": target the default branch of donethat-trust,
   donethat-firebase, donethat-webapp, donethat-website, donethat-wxt and donethat-zapier,
   rule "Require workflows to pass before merging" with this repo and ref `main`, for
   `.github/workflows/secrets.yml`. Public donethatai repos use GitHub's own secret scanning.
2. Organization ruleset "Security scan": target the default branch of every repo in the AI
   review ruleset, rule "Require workflows to pass before merging" with this repo and ref
   `main`, for `.github/workflows/sast.yml` and `.github/workflows/deps.yml`.
3. In each covered repo: keep `secrets`, `sast` and `deps` in the required status checks.
   Exceptions stay in that repo, on its base branch: `.gitleaksignore`, `.semgrepignore` and
   `osv-scanner.toml`.

## Repos outside the organization

Rulesets only exist in organizations, so the heychristoph repos call the workflows instead,
from two short files whose names match the Actions policy that lets public repos use
`pull_request_target`:

`.github/workflows/ai-review.yml`:

```yaml
name: AI review
on:
  pull_request_target:
    types: [opened, synchronize, reopened, ready_for_review, edited]
permissions: {}
jobs:
  ai-review:
    uses: donethatai/.github/.github/workflows/ai-review.yml@main
    permissions:
      contents: read
      issues: read
      pull-requests: write
      statuses: write
    secrets:
      OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
```

`.github/workflows/secrets.yml`:

```yaml
name: Security scans
on:
  pull_request_target:
    types: [opened, synchronize, reopened]
permissions: {}
jobs:
  secrets:
    uses: donethatai/.github/.github/workflows/secrets.yml@main
    permissions: { contents: read, statuses: write }
  sast:
    uses: donethatai/.github/.github/workflows/sast.yml@main
    permissions: { contents: read, statuses: write }
  deps:
    uses: donethatai/.github/.github/workflows/deps.yml@main
    permissions: { contents: read, statuses: write }
```

Each repo needs its own `OPENAI_API_KEY` secret (organization secrets don't reach it), and a
public repo needs the Actions policy that allows `pull_request_target` for these two files
(Settings > Actions > Policies).

## Safe Chain action

`.github/actions/safe-chain` installs the latest [Aikido Safe Chain](https://github.com/AikidoSec/safe-chain),
so package installs in a job's later steps block known-malicious packages and versions younger
than 48 hours. Every job that runs npm ci, npm install or npx adds, after actions/setup-node:
`- uses: donethatai/.github/.github/actions/safe-chain@main`. `safe-chain-test.yml` tests it on
Linux, macOS and Windows when a pull request changes it. The file's top comment says how it works.

## Security bot

`security-bot.yml` acts as the "security bot" GitHub App, installed on all repos of donethatai
and heychristoph. Daily, on every merge to main that changes `security/`, and by hand (with an
optional dry run), on every repo the App can see except archived ones, it:

- turns on Dependabot alerts and Dependabot security updates where they are off;
- on public repos, turns on secret scanning and push protection where they are off (private
  repos would need a paid plan);
- applies the Dependabot alert dismissals in `security/dismissals.yml`.

`security/dismissals.yml` is the one list of dismissals for every repo of both owners: dismiss
alerts only through it. Each entry names the repo, alert number, package, GHSA id, reason
and the evidence (at most 280 characters). An alert is dismissed only while it is open and its
package and GHSA id match, so a wrong number never dismisses another alert. Entries land only
by pull request here, so they get the AI review and the required checks; the `dismissals`
check validates the file. The weekly Dependabot review task opens those pull requests, with
the evidence, and reads each run's `results` artifact: what changed, was dismissed or skipped,
and every error. A run fails if any repo errored.

Setup:

1. The App, installed on all repos of donethatai and of heychristoph, with repository
   permissions Dependabot alerts read and write, Administration read and write, Secret
   scanning alerts read, Contents read, Metadata read.
2. In donethatai, organization variable `SECURITY_BOT_CLIENT_ID`, available to this repo.
3. In this repo, environment `security-bot` with deployment branches limited to `main`, holding
   secret `SECURITY_BOT_PRIVATE_KEY`. Never an organization or repo secret: a workflow on any
   branch could read those, and the App has admin write on every repo. Without them, runs fail
   with "security bot not configured".

## Pull request template

`.github/pull_request_template.md` is the default template for every repo in the organization
that has none of its own, private repos included. Change it here; don't add copies to repos.
