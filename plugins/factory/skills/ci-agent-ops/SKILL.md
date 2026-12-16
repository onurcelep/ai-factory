---
name: ci-agent-ops
description: Operating and diagnosing the @claude CI pipeline. Use when a @claude workflow run or auto PR review misbehaves (green check but no PR opened, no review note, instant finish, silent failure), when verifying CI-agent health, or before changing claude*.yml workflows or the CLAUDE_CODE_OAUTH_TOKEN secret.
---

# CI agent ops

How to read, verify, and debug the @claude GitHub Action pipeline. Written
from a real multi-cause outage; every rule below was paid for.

## Where the workflows live

The `claude*.yml` files in a stamped repo are callers: triggers, a
permission ceiling and a `uses:` line. The job, its model pin, its
allowlist and its assertion steps run from
`.github/workflows/reusable-claude*.yml` on the marketplace repo's default
branch. A run's log names the exact file and commit on its `Uses:` line.
The `factory` plugin a run loads comes from that same commit: the job
checks the marketplace repo out there and installs the plugin from the
checkout, so a caller pinned to a ref runs that ref's skills.
A fix to a job is a PR on the marketplace repo and reaches every repo at
its next run; only triggers and the permission ceiling are changed in the
repo itself.

## Health signals (never trust the check color)

The action can report a green check on a run that did nothing. Judge health
by artifacts and by the result JSON in the run log:

- **Healthy:** `"is_error": false`, double-digit `num_turns`, nonzero
  `total_cost_usd`, and the expected artifact exists (a pushed `claude/`
  branch + "Create PR ➔" link on the issue, or a posted review note).
- **Dead on arrival:** `is_error: true`, `num_turns: 1`, `total_cost_usd: 0`,
  ~2s duration. The tracking comment sticks at "I'll analyze this and get
  back to you", or a review check is green with no review comment. The run
  did no work, whatever the check says.
- **Honest failures** (`error_max_turns`, push 403) report as failures;
  read the last comment for what blocked it.
- **Ran healthy, posted nothing:** `is_error: false`, real turns and cost —
  and zero comments/reviews on the PR. The review assertion fails this
  case explicitly since 0.6.7; treat the PR as not reviewed and retry with
  a new push. The denial count in the result JSON (the `permission_denials`
  list; older action versions reported `permission_denials_count`) splits
  it into two causes with opposite fixes, and the self-report comment names
  which:
  - **Denials > 0: blocked from acting**, and the agent "completed" by
    narrating. Over ~20 means the agent's instructions and its tool
    allowlist disagree — see the role contracts in ai-factory's
    `docs/SECURITY-MODEL.md`.
  - **Denials == 0: it could post and chose not to.** `/code-review` opens
    with an eligibility gate that stops without posting on PRs it reads as
    automated or trivially correct, and a propagation PR says exactly that
    in its own body — a few turns, a fifth of a dollar, no comment. The
    review prompt overrides the gate since 0.6.13; a recurrence means the
    override needs strengthening, and rotating the token or widening the
    allowlist fixes nothing. Read the agent's stated reason in the
    preserved execution log.

  Check one signature before trusting either branch, at any denial count:
  if the agent's final result text says it is *waiting* on subagents and
  its `Agent` calls were answered "Async agent launched", the run ended
  with backgrounded subagents still pending. The agent workflows set
  `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1` through the action's `settings`
  input to prevent this since 0.6.14; check it is still there.
- **Anti-tamper skip (looks dead, is not):** whenever a PR's
  `claude*.yml` workflow file differs from the default branch's copy, the
  action refuses to run and produces an instant no-artifact run. The
  trigger is the difference, not the edit: a PR stacked on a branch that
  edits the workflow is skipped too, without touching the file itself.
  The file compared is the repo's caller. A change to the reusable
  workflow in the marketplace repo causes no skip in other repos, and a
  PR there that changes it is reviewed by the version on its `main`.
  This is NOT a token failure: do not rotate anything. Since 0.6.11 the review assertion reports this case **green**
  with a `::notice` plus a self-report comment saying the review was
  skipped (before that it was a deliberate red, which taught operators to
  wave off reds on exactly the PRs that change CI). Expected on
  factory-update PRs that touch workflows; the run behaves normally again
  after merge. Discriminate by reading the run log for "Workflow
  validation failed". Nothing else on this step passes green: a review
  that ran and posted nothing, or the dead-token signature, is still red.

## Self-reports: read the comment before the logs

Since 0.6.4 the health assertion explains itself: the responder and
review workflows post/update a marked comment (`factory:ci-self-report`)
on the triggering issue/PR naming the cause (anti-tamper skip vs silent
failure vs dead-token signature). Read the comment, not the check color:
the anti-tamper skip posts one on a **green** run. A failing smoke test
files/updates a **"CI health: Claude smoke test failing"** issue. Check those first; dig
into run logs only when no self-report exists (which is itself a signal —
the assertion step never ran).

**Evidence to download, not reconstruct:** since 0.6.7 the review workflow
preserves the full execution trace as a run artifact
(`claude-review-execution-<run id>`, 14-day retention) whenever the
assertion fails or the denial count is high. It lists every tool call and
every denial — start diagnosis there instead of grepping suppressed logs.

## Diagnosis order for dead-on-arrival runs

The real error is hidden by default. Do these in order; do not ship a fix
before one of them has named the cause:

0. **Retry once first.** Transient API errors produce the exact same
   instant-`is_error`/$0 signature as a dead token (observed live: two
   repos' runs blipped simultaneously and both succeeded on retry, via a
   "@claude please retry" comment). Only a failure that *reproduces* on
   retry warrants the investigation below.
1. **Surface the error:** add `show_full_output: true` to the action step
   in the reusable workflow on the marketplace repo and merge it there.
   It applies to every repo's next run, so revert it once you have the
   log. Read the SDK stream in the next run's log.
2. **Suspect the OAuth token first:** `CLAUDE_CODE_OAUTH_TOKEN` going bad
   produces exactly this signature. Rotate with `claude setup-token`, then
   `gh secret set CLAUDE_CODE_OAUTH_TOKEN -R <repo>`.
   **Trap:** you cannot verify a token locally with
   `CLAUDE_CODE_OAUTH_TOKEN=... claude -p ...` — the CLI silently prefers
   keychain credentials and succeeds with any garbage value. Verify only
   in CI (smoke test below).
3. **Discriminate with a cross-repo A/B:** trigger @claude in a sibling
   repo sharing the same secret value. Same failure → token/account.
   Works there → this repo's config. One run answers what hours of log
   archaeology cannot.
4. **Only then consider version regressions.** A correlation across a gap
   with no runs in it ("last good used build A, first bad used build B")
   is not evidence — every variable that changed in that window is equally
   suspect. Do not pin action SHAs on correlation alone.

## Smoke test (the only real verification)

After any change to tokens, workflows, permissions, or the App
installation, run one full loop before declaring health:

1. Open an issue: "@claude this is a CI health check. Reply with a one-line
   comment saying 'pong' and do nothing else." → verifies token + model.
2. For full verification, give it a real one-file micro-task instead →
   verifies push (`claude/` branch appears with a "Create PR ➔" link),
   then open the PR from that link → verifies the auto review posts.
3. Delete or close the smoke issue afterwards.

Known plumbing facts (why the loop is shaped this way):

- Branch pushes and PR creation use the **workflow token**, so the
  workflow needs `contents/pull-requests/issues: write` (the App token
  only covers comment posting; with read-only permissions every implement
  task dies at `git push` 403 while comments still work).
- Even with write permissions, pushes that modify `.github/workflows/`
  files are rejected ("without workflows permission"). Don't retry:
  apply everything else, revert the workflow-file part, and report the
  remaining diff for a human to apply.
- The action never opens the PR itself: it pushes and posts a prefilled
  "Create PR ➔" link. This is by design — a PR created by the workflow's
  own token would not trigger `pull_request` workflows (GitHub
  anti-recursion), silently skipping the auto review. A human (or a local
  session under the owner's token) opens the PR.
- `main` must be guarded by a ruleset (require PR) where the plan allows,
  never by under-granting workflow permissions: a safety property that
  falls out of a misconfiguration disappears when the misconfiguration is
  fixed.
- `--max-turns` must fit implement-and-PR tasks (~15–25 turns; the
  responder job carries a higher cap as a circuit breaker, pinned in the
  reusable workflow).
- The action skips any run whose caller file differs from the repo's
  default branch, for manually started runs as well as pull requests. A
  caller edit, such as pointing `uses:` at a test branch, therefore has
  to be merged before it can be tried. A smoke test skipped this way
  fails and files a "CI health" issue although nothing is wrong with the
  token; close it.
- Each responder and review run logs `Plugin marketplace: <repo> at
  <commit>` before the action starts. That is the commit its `factory`
  skills came from.

## Incident hygiene

- Keep diagnosis-in-progress out of permanent public artifacts. PR bodies
  and issue comments get short, final, neutral text; the running theory
  lives in the session or in `docs/memory/` once verified. Never autolink
  an external upstream issue (`owner/repo#N` or URL) from a public PR or
  comment — it creates an un-deletable "mentioned" event on the upstream
  tracker.
- After the incident, record the verified diagnosis in `docs/memory/`
  (per `factory:repo-memory`) in the same PR as the fix, and delete noisy
  retry/error comments from the affected issues.
