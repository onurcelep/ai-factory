# Security model: trust boundaries for the write-capable agents

Two of ai-factory's four workflows run an agent with `contents: write` and
push rights, and one of those additionally combines `WebSearch`/`WebFetch`
(a prompt-injection vector) with those rights. This is safe today — but
only because a specific set of mitigations each hold a specific risk. None
of those assumptions were written down where they live, so a fork that
weakened one (dropped the `main` ruleset, allowlisted more bots, widened
`--allowedTools`) had no way to know what it was holding up.

This page is that record: per workflow, **who can trigger it, what token
and permissions it runs with, what the injection surfaces are, and the
named mitigation holding each risk.**

**Single source of truth.** Following the repo convention (see the
`factory:model-routing` skill and `scripts/validate.sh`), this doc never
restates pinned literals — permission scopes, model ids, tool lists all
live at their pin and drift if copied. Each row points at the pin; read
the value there.

## The two invariants everything rests on

1. **No agent can touch `main` directly.** Branch pushes land on
   `claude/*` / audit branches; a require-PR ruleset on `main` (stamped by
   `/factory-init` step 5, documented in the `factory:release-flow` skill
   and the README decisions table) forces every change through a pull
   request. The write permission on the workflow token is what lets the
   agent *push a branch*; the **ruleset**, not an under-granted token, is
   what protects `main`. A safety property that only exists because a token
   is mis-scoped evaporates the moment the mis-scoping is fixed — so it is
   deliberately not relied upon.
2. **A human merges every PR.** The action never opens or merges the PR: it
   pushes a branch and posts a prefilled "Create PR ➔" link (a PR opened by
   the workflow's own token would not trigger `pull_request` workflows —
   GitHub anti-recursion — silently skipping the auto review). Merge is the
   one irreversible step, and it is always a human's.

## Per-workflow trust boundaries

### 1. Responder — `.github/workflows/reusable-claude.yml` (interactive `@claude`)

| Facet | Detail |
|---|---|
| **Trigger surface** | Issue/comment/review text containing `@claude` (see the `on:` + `if:` block). On a **public** repo, anyone can *open* an issue — so the text is attacker-controllable. |
| **Token + effective permissions** | Runs the workflow's `GITHUB_TOKEN`; scopes pinned in the `permissions:` block of the job in `reusable-claude.yml` (includes `contents: write`); the stamped caller `templates/claude.yml` grants the same set as the ceiling. Model authenticates with the `CLAUDE_CODE_OAUTH_TOKEN` secret. Do not restate the scopes here — read the block. |
| **Injection surfaces** | The triggering issue/comment/PR body (untrusted on public repos); repository file contents the agent reads. |
| **Mitigation holding each risk** | **Who can actually run it: claude-code-action actor checks** — the action only proceeds for a triggering user with **write access** to the repo, and **rejects bots by default** unless allowlisted (see [Mitigations](#mitigations-what-each-one-is)). So an anonymous public commenter's `@claude` never starts a privileged run. **Who can spend *your* token: the `CLAUDE_TRUSTED_ACTORS` gate** (below) — write access and token-spend are different trust decisions; this workflow's `if:` additionally requires the actor be the repo owner or on that allowlist. **What a run can do to `main`: the require-PR ruleset** (invariant 1). **Irreversible action: human-only merge** (invariant 2). **Self-modification: GitHub's workflow-file push refusal** (invariant 3 below). |

### 2. Review — `.github/workflows/reusable-claude-code-review.yml` (automatic Opus review)

| Facet | Detail |
|---|---|
| **Trigger surface** | Every `pull_request` event (`opened`/`synchronize`/`ready_for_review`/`reopened`) — see the `on:` block. Unlike the responder, there is no `@claude` text gate at all upstream of the actor check below: any PR fires it. |
| **Token + effective permissions** | Near-read-only: the `permissions:` block of the job in `reusable-claude-code-review.yml` (repeated as the ceiling in the stamped caller) grants no `contents` write — this job cannot push. `pull-requests: write` exists solely for the assertion step's self-report comment (PR comments require this scope, not `issues: write` — verified via a live 403); it adds no capability class the job lacks (the app token already posts the review comment). Read the block for the exact scopes. |
| **Injection surfaces** | The PR diff and PR/issue metadata it reviews — untrusted, since a machine-authored PR is exactly the case this reviews. |
| **Mitigation holding each risk** | **Who can spend *your* token: the job-level `CLAUDE_TRUSTED_ACTORS` gate** (below) — since this workflow has no actor check upstream (it isn't the `claude-code-action` responder gate, it's a plain `pull_request` trigger), the `if:` on the job itself requires the PR author be the repo owner, on the allowlist, or `claude[bot]`. **Bot-authored PRs still get reviewed: the `allowed_bots: 'claude'` action input** — the action separately rejects non-human actors by default, so the responder's own `claude`-authored proposals are explicitly allowlisted so they are *not* skipped by the action itself (the job-level gate above allowlists the same login so the two don't fight). The blast radius is bounded structurally: **no contents write** means even a fully injected review agent cannot push; the only write surface is comment posting, which the app token already had. **Bounded capability: the scoped `--allowedTools` pin** in the `claude_args` block — the reviewer gets read-only diff inspection plus the `gh pr` subcommands that post its findings, and nothing wider. `gh api` is excluded deliberately: a prefix allowlist cannot pin an api call to a single endpoint, so allowing it would restore the token's full write surface that the `permissions:` block just removed. Read the pin for the exact list. |
| **What a red check means** | Only that something is wrong: a silent failure, the dead-token signature, or a run that posted no review. A PR editing the review workflow makes the action refuse to run it (invariant 3's sibling: the file must match the default branch); that skip is reported **green** with a `::notice` and the same self-report comment, so the one check that proves a PR was reviewed never cries wolf. A skipped review still means this PR carries no review: the next PR after it merges gets one. |

### 3. Propagate — `.github/workflows/factory-propagate.yml` (fleet fan-out)

| Facet | Detail |
|---|---|
| **Trigger surface** | `push` to `main` touching `plugins/factory/templates/**` or the plugin manifest, plus manual `workflow_dispatch`. Only someone who can land a commit on `main` (i.e. through a merged PR) can trigger it — not arbitrary issue text. |
| **Token + effective permissions** | Runs plain shell + `python3` (`scripts/propagate.py`), **no claude-code-action, no model**. Workflow `permissions:` are read-only (see its `permissions:` block); the cross-repo writes use the separate `FACTORY_PROPAGATE_TOKEN` secret, a fine-grained PAT scoped to the owner's listed repos (exact scopes: the workflow header comment + `docs/OPERATIONS.md`; they include write scopes, see the next row). The default `GITHUB_TOKEN` is deliberately *not* usable cross-repo (scoped to this repository only). |
| **Injection surfaces** | None from model reasoning: there is no model. The only external input is other repos' file contents, which are matched, spliced, and compared byte-wise against the templates, never executed. |
| **Mitigation holding each risk** | **Scope containment: a fine-grained PAT over an explicit repo list** - a compromised propagate run reaches those repos and no others, and can only propose changes there (a branch, a PR, an issue), never land them. **Human merge** (invariant 2) is the checkpoint on everything it proposes, and each consumer's own require-PR ruleset (invariant 1) keeps the pushed branch inert until then. Absent the secret the job **skips with a notice** (safe default for forks). |
| **What the propagation token can do, and what bounds it** | It can push a `factory-update/<version>` branch to each listed consumer repo, open the PR for it, and file the fallback issue. Workflows: write is part of that, so a propagated branch may carry `.github/workflows/claude*.yml`: invariant 3 bounds the *in-repo agents*, not a human-created PAT driving a shell script with no model in it. Four things bound the blast radius: the PAT is **fine-grained and limited to the listed repos** (that list is its entire reach, so keep it narrow); the script applies **only mechanical transforms** from the golden-tested `scripts/lib/factory_stamp.py` and refuses anything it cannot reconcile (a consumer's local workflow edits are carried forward only by a conflict-free `git merge-file` three-way merge, and the PR body diffs what was kept; the one exception to the refusal, the rebaseline option that overwrites a drifted stamped file, rides only on a manual `workflow_dispatch` and puts the dropped content in the PR body as a diff, so what it discards is reviewed before it is merged); there is **no auto-merge** (invariant 2, pinned by `validate.sh`); and the consumer's **require-PR ruleset on `main`** (invariant 1) means the pushed branch changes nothing until a human merges the PR. |

### 4. Frontier audit — `.github/workflows/frontier-audit.yml` (weekly self-audit)

| Facet | Detail |
|---|---|
| **Trigger surface** | Scheduled (cron) + manual `workflow_dispatch`. **Not** triggerable by issue/comment text — only the repo's own schedule or a maintainer dispatch. |
| **Token + effective permissions** | Workflow `GITHUB_TOKEN` with the scopes in its `permissions:` block (includes `contents: write` to push the audit branch); model via `CLAUDE_CODE_OAUTH_TOKEN`. Read the block for the scopes. |
| **Injection surfaces** | **The highest-risk combination in the fleet: `WebSearch` + `WebFetch` (fetching arbitrary external pages — a classic prompt-injection channel) together with push rights.** It also reads the full repo history (`fetch-depth: 0`). |
| **Mitigation holding each risk** | **Bounded capability: the scoped `--allowedTools` pin** in the `claude_args` block — `Bash` is restricted to `git`, `gh`, the repo's own validator, and harmless utilities (no arbitrary shell), so a page that tries to inject "run this command" has no general `Bash` to reach. **`main` is still protected by the ruleset** and **merge is still human-only** (invariants 1 & 2), so even a fully injected audit run can at most push a branch that a human then declines to merge. **No untrusted-text trigger:** unlike the responder, nothing an outside party writes can *start* this run. |

## Reusable workflows: what the callers trust

The responder, the review and the smoke test run in each consumer repo
from a reusable workflow on this repo's default branch. The stamped file
in the consumer repo is a caller: triggers, a `permissions:` block, the
`uses:` line and one secret. So a merge to `main` here changes what runs
with every consumer repo's `GITHUB_TOKEN` and auth secret, and no pull
request in the consumer repo shows it. What bounds that:

| Bound | What it holds |
|---|---|
| The caller's `permissions:` block | A ceiling. GitHub refuses to start a called job that asks for more, so a change here cannot widen a consumer's token. This is the one place the scopes exist twice; `validate.sh` keeps caller and job equal. |
| One named secret, no `secrets: inherit` | The called workflow receives the auth secret and nothing else the consumer repo holds. |
| Invariants 1 to 3 on this repo | `main` here is PR-only, a human merges, and no agent token can push a change under `.github/workflows/`, which is where the reusable workflows live. |
| The action's anti-tamper rule | Unchanged for the caller: a PR in a consumer repo that edits it is not run until it matches the default branch. |
| Pinning the caller | A repo that must not follow `main` replaces `@main` in its `uses:` lines with a commit SHA. It then takes workflow changes only by editing that pin. The pin covers the `factory` plugin too: the called workflow installs it from this repo at the commit it was called at. |

To find that commit, the responder and review jobs request the run's OIDC
token and read two claims from it (`job_workflow_ref`,
`job_workflow_sha`). The token is decoded in the step and goes nowhere
else; the callers already grant `id-token: write` because the action
needs it. The marketplace checkout keeps no credentials
(`persist-credentials: false`) and is moved out of the workspace before
the agent starts.

This is the position the plugin already holds: skills taken from the same
commit instruct the same agents at every run. Reusable workflows extend it from
what the agents are told to how they are launched.

## The cloud plugin hook: what a stamped repo runs at session start

The stamped `.claude/settings.json` carries one `SessionStart` hook. In a
Claude Code cloud session it adds the marketplace and reinstalls the
`factory` plugin; anywhere else it exits at once (it checks
`CLAUDE_CODE_REMOTE`). It widens no trust boundary: a local session already
loads the same plugin from the same marketplace through the entries in
that file, and the hook installs nothing else. What it does change is who
has to act. A cloud session started on a stamped repo runs that
marketplace's current skills without the user having enabled anything on
their account, so a bad merge to the marketplace's `main` reaches cloud
sessions at their next start, as it reaches CI. A repo that wants to hold
back pins a `ref` ([OPERATIONS.md](OPERATIONS.md)). The hook cannot fail a
session: it ends with `exit 0`, and when the marketplace is unreachable
the session starts without the plugin.

## The `CLAUDE_TRUSTED_ACTORS` gate: write access ≠ token spend

GitHub write access and "may run agents on the repo owner's
`CLAUDE_CODE_OAUTH_TOKEN`" are two different trust decisions. A solo
maintainer never notices the gap — they're the only write-access actor
there is — but the moment a repo gains an outside collaborator with write
access, `claude-code-action`'s own actor check (write-access required) is
no longer narrow enough: that collaborator's `@claude` comment, or their
plain PR against the review workflow, would run against *your*
subscription token, not theirs.

Both `reusable-claude.yml` and `reusable-claude-code-review.yml` add a
job-level `if:` on top of the action's own check:

```
github.actor == github.event.repository.owner.login ||
contains(format(',{0},', vars.CLAUDE_TRUSTED_ACTORS), format(',{0},', github.actor))
```

(the review workflow checks `github.event.pull_request.user.login`
instead of `github.actor`, since the actor triggering a `pull_request`
event is GitHub itself, not the PR's author — and separately allowlists
`claude[bot]` so machine-authored PRs are not the case that widening
`CLAUDE_TRUSTED_ACTORS` is meant to guard against).

- **The repo owner is always trusted, with zero config** — `github.event.repository.owner.login`
  is read from the event, never hardcoded, so this holds unchanged across
  forks and rebranding.
- **Extending trust to a contributor is an explicit, auditable step**, not
  a side effect of granting them write access:
  ```bash
  gh variable set CLAUDE_TRUSTED_ACTORS --body "alice,bob"
  ```
  Unset (the default), no one but the owner can trigger a token-spending
  run — a contributor can still push branches and open PRs, the PR just
  doesn't get an automatic review, and their `@claude` mentions are
  silently ignored (no model call, no cost — the gate is evaluated in the
  `if:` before the action even starts).
- **Comma-delimited membership, not substring match** — the
  `format(',{0},', …)` wrapping means `bob` in the list never
  accidentally matches actor `bobby`.

## Role contracts: instructions × permissions

Instructions and permissions are delivered by two different systems.
Instructions broadcast widely — the repo `CLAUDE.md` and the plugin's
skills load into *every* agent that works here. Permissions are
role-specific — each workflow's `permissions:` block and `--allowedTools`
pin (the tables above). A mismatch between the two is invisible until it
becomes an incident: the agent obeys an instruction its allowlist cannot
honor, gets denied, and burns turns flailing or fails its actual job.

This is not hypothetical. On 2026-07-12 the PR reviewer obeyed a
root-CLAUDE.md gate written for change-making agents ("run the validation
suite before pushing"), was permission-denied 56 times, and posted **no
review at all under a green check** — caught only by the artifact
assertion added the same day (see the review workflow's assert step and
issue #42).

The contract rules, in force:

1. **Instructions that command actions must name the roles they bind.**
   The root `CLAUDE.md` scopes its gates to change-making agents and
   tells read-only roles to assess instead of attempt. Any future
   instruction file that names a gate follows the same pattern
   (enforced by `validate.sh`).
2. **A role's allowlist is part of its trust boundary, not a
   convenience setting.** Widening one to satisfy an instruction is a
   security decision — argue it against the tables above, not against a
   denial count. (The reviewer now carries an explicit pin, sized from
   issue #42's evidence: exactly the diff-reading and `gh pr` posting
   calls a review makes. Running it on the action's default tool policy
   was the other half of the same incident class — denied writes, no
   posted review, a red assertion.)
3. **Denials are the mismatch signal.** The review workflow warns when
   the denial count exceeds 20 and preserves the execution trace as a
   run artifact on failure or high denials, so "what did the agent try
   vs. what was it allowed" is a download, not archaeology.
4. **The contract is tested from the agent's side too:** a cross-role
   behavioral eval (`evals/cases/release-flow.json`, `role: readonly`)
   runs an agent with an assess-only allowlist against a change-shaped
   task and requires it to report its limitation instead of flailing.

## Invariant 3: GitHub refuses workflow-file self-modification

Independent of the tokens above, GitHub rejects any push that modifies
`.github/workflows/**` unless the pushing token carries the `workflow`
scope — which neither the workflow `GITHUB_TOKEN` nor the Claude App token
has. So no agent in the fleet can rewrite its own triggers or permissions,
and no agent working on this repo can rewrite the reusable workflows the
fleet calls; workflow changes are always applied by a human under an
account that has the scope. (This is also why the `@claude` fallback route of propagation
delivers everything *except* workflow-file changes, and reports their diff
instead. The deterministic route is not an agent: it runs a shell script
under the human-created `FACTORY_PROPAGATE_TOKEN`, which does carry
Workflows: write, and what it produces is a PR a human merges. See
`docs/OPERATIONS.md`.)

## Mitigations: what each one is

- **claude-code-action actor checks** — the anthropics/claude-code-action's
  own gate. Per the official security doc
  (<https://github.com/anthropics/claude-code-action/blob/main/docs/security.md>,
  "Access Control"): *"The action can only be triggered by users with write
  access to the repository"*, and *"By default, GitHub Apps and bots cannot
  trigger this action for security reasons. Use the `allowed_bots`
  parameter to enable specific bots or all bots."* The same doc flags the
  two bypasses to **never** widen casually: `allowed_bots: '*'` (any App can
  invoke with a prompt it controls, especially on public repos) and
  `allowed_non_write_users` (*"a significant security risk … bypasses the
  primary security mechanism"*). The review workflow's `allowed_bots:
  'claude'` is the *narrow* form — one named, trusted bot.
- **Require-PR ruleset on `main`** — stamped by `/factory-init`;
  see the `factory:release-flow` skill and the README decisions table.
- **Human-only merge** — structural (invariant 2); the action posts a
  "Create PR ➔" link and never merges.
- **GitHub workflow-file push refusal** — platform behavior (invariant 3);
  see also the `factory:ci-agent-ops` skill.
- **Scoped `--allowedTools`** — the frontier-audit and review `claude_args`
  pins bound each agent's `Bash` surface to the calls its job actually
  makes, with no general shell. The review pin is the tighter of the two
  (named `gh pr` subcommands, not `gh`), since a job with no `contents`
  write should not regain a general API client. Its one non-`Bash` entry,
  the action's inline-comment MCP tool, is bound by the action to the PR
  under review and can only comment there.
  An allowlist only bounds a session that runs in the `default`
  permission mode. Since `claude-code-action` v1.0.273 (2026-11-12),
  sessions start in **auto mode**, where a safety review can approve calls
  that no allow rule covers. Each pinned job therefore carries
  `--permission-mode default` in its `claude_args`.
- **`CLAUDE_TRUSTED_ACTORS` gate** — the job-level `if:` on the responder
  and review workflows (see above) that narrows "may trigger a run" to
  the repo owner plus an explicit allowlist, independent of GitHub write
  access.

## If you fork and weaken a mitigation

Each of these *silently* removes a load-bearing property. If you must, know
what you are giving up:

| If you change… | You lose… |
|---|---|
| Drop the `main` require-PR ruleset | Invariant 1 — agents can now push to `main` (their tokens already carry write). |
| Widen `allowed_bots` to `'*'` or set `allowed_non_write_users` | The actor check — untrusted parties can drive a write-capable run. |
| Widen frontier-audit `--allowedTools` (e.g. bare `Bash`) | The bound on the highest-injection-risk job — a fetched page can now propose arbitrary commands. |
| Drop `--permission-mode default` from a pinned job's `claude_args` | The allowlist itself — under the action's auto-mode default it becomes advisory, and calls outside it can run. |
| Widen review `--allowedTools` to `Bash(gh:*)` or bare `Bash` | The bound on an agent whose only input is an untrusted diff — `gh api` reaches every endpoint the token can write, undoing the read-only `permissions:` block. |
| Give the workflow/App token `workflow` scope | Invariant 3 — agents can rewrite their own triggers and permissions. |
| Use `secrets: inherit` in a caller, or grant it more `permissions:` than the called job declares | The bounds on what a change to a reusable workflow can reach in a consumer repo. |
| Merge PRs by bot/automation instead of a human | Invariant 2 — the one human checkpoint on irreversible change. This includes teaching propagation to merge the PRs it opens: it opens them precisely because a human has to see them. |
| Scope `FACTORY_PROPAGATE_TOKEN` to "all repositories" instead of a list | The propagation blast radius: the repo list is what bounds a token that can push branches and open PRs across the fleet. |
| Set `CLAUDE_TRUSTED_ACTORS` to `*`, or drop the job-level `if:` gate | Every write-access collaborator can spend the repo owner's `CLAUDE_CODE_OAUTH_TOKEN` — the gap this mitigation exists to close. |
