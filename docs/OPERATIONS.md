# Operating plasmid

The one page that answers "what do I run, and when". Written for someone
who has never seen this system. This is the *keep it healthy* half of the
documentation pair; the *use it well* half — daily work inside a stamped
repo — is [WORKING.md](WORKING.md).

## The mental model: five channels

Everything plasmid ships travels on exactly one of five channels. When
something changes, ask "which channel does it ride?" — that determines
what, if anything, you do.

| What changed in plasmid | Channel | Reaches CI agents | Reaches local sessions | You do |
|---|---|---|---|---|
| **Plugin content** — skills, agents, hooks (`plugins/factory/{skills,agents,hooks}/`) | Plugin marketplace | Automatically, next @claude run (workflows install the plugin fresh every run, from the commit their caller names, `main` by default) | After `claude plugin update factory@<marketplace>` (or the periodic cache refresh) | Nothing per repo; update the local plugin per machine. Cloud sessions reinstall it at every start ([convergence table](#convergence-time-per-environment)) |
| A **workflow job** — responder, review, smoke test (`.github/workflows/reusable-claude*.yml`) | Reusable workflow, called from each repo | Automatically, next run of the repo's caller | Not applicable | Nothing per repo ([rollback and pin](#a-workflow-change-on-main-breaks-ci-agents)) |
| A **template** — workflow callers, settings (plugin entries and the cloud-session hook), the `CLAUDE.md` block (`plugins/factory/templates/`) | `/factory-update`, per repo | After the update PR merges | Same | Merge the auto-filed update PR (or run `/factory-update` manually) |
| A **seeded memory** (`templates/*.md` fact files) | `/factory-init`, new repos only | On repos initialized after the change | Same | Nothing — existing repos own their memory files |
| Repo content (`## Project`, `docs/memory/`, code) | None — repo-owned | — | — | Factory never touches it |

The first two rows have no version gate: an edit on `main` reaches
the whole fleet at each environment's next turnover, with no release step.
That is deliberate (freshness over ceremony), but it needs a rollback
story and a stability escape hatch — see
[Rolling back a bad skill](#rolling-back-a-bad-skill-and-pinning-against-one).

## Lifecycle

### Onboard a brand-new repo

```
/factory-init          # stamps workflow callers, settings, CLAUDE.md, memory index
```

Then follow its checklist: install the Claude GitHub App, set
`CLAUDE_CODE_OAUTH_TOKEN`, commit via PR, and **run the smoke test it
prints** — a pipeline that has never completed one loop (issue → @claude →
branch → PR → review) is not set up. The init also protects `main` with a
require-PR ruleset where the plan allows.

Only the repo owner can trigger a run by default — adding a collaborator
with write access does **not** let them spend your `CLAUDE_CODE_OAUTH_TOKEN`
until you explicitly extend `CLAUDE_TRUSTED_ACTORS` (see
[SECURITY-MODEL.md § The `CLAUDE_TRUSTED_ACTORS` gate](SECURITY-MODEL.md#the-claude_trusted_actors-gate-write-access--token-spend)).

### Onboard an existing repo (created before plasmid)

Same command. `/factory-init` is designed for this case:

- An existing `CLAUDE.md` is preserved whole — it moves under `## Project`
  (headings demoted one level), and the standard block is added around it.
  Nothing is deleted or rewritten.
- An existing `.claude/settings.json` is merged, not replaced.
- Existing workflows with the same names get a diff-and-confirm, never a
  silent overwrite.
- `docs/memory/` content is never touched if present.

After onboarding, the repo is maintained exactly like a new one.

### Maintain a stamped repo

**Target: nothing.** With the propagation workflow enabled (below), a
template change on plasmid's main opens a `factory-update to <version>`
PR in every stale repo, workflow files included. Your only recurring job
is the merge button. A repo whose stamped files the mechanical stamp
cannot reconcile gets the `@claude` update issue instead, with the reason
in the body.

Manual fallbacks, any time:

- `/factory-status` — fleet check: every stamped repo, its stamped
  version vs latest, plus your local plugin version.
- `/factory-update` — refresh one repo by hand (also accepts a git ref to
  pin, or `local` for offline).

## Enable automatic propagation (one-time, ~2 minutes)

1. Create a fine-grained PAT for your account, scoped to the repositories
   you want propagated, with these repository permissions:
   **Contents: write**, **Pull requests: write**, **Workflows: write**,
   **Issues: write**.
2. `gh secret set FACTORY_PROPAGATE_TOKEN -R <owner>/<this-repo>`

Why each scope: Contents to push the stamped branch, Pull requests to open
the PR, Workflows because a stamped branch contains
`.github/workflows/claude*.yml` and GitHub rejects a push touching those
without it, Issues for the fallback route below. Scope the PAT to the repo
list you actually propagate to, not "all repositories": that list is the
blast radius (see
[SECURITY-MODEL.md](SECURITY-MODEL.md#per-workflow-trust-boundaries),
propagate row).

Done. On every merge to main that touches `plugins/factory/templates/**`
(or the plugin version), `.github/workflows/factory-propagate.yml` scans
your repos for the factory stamp, compares versions, and for each stale
repo clones it, runs the mechanical stamp
(`scripts/lib/factory_stamp.py`, the same reference implementation the
golden tests pin), commits on `factory-update/<version>` as "plasmid
propagation", pushes, and opens the `factory-update to <version>` PR.
Reruns for the same version update that branch and PR in place
(force-with-lease on that branch only). Without the secret, the workflow
skips with a notice — propagation is opt-in.

**Nothing is merged for you.** Propagation stops at an open PR; merging
stays the human checkpoint it has always been
([SECURITY-MODEL.md](SECURITY-MODEL.md) invariant 2).

**Local edits to a stamped caller are kept.** The stamped workflow files
are callers: triggers, a permission ceiling and a `uses:` line. The job
they run is not in the repo, so a repo cannot edit it; a repo that needs
a different job stops calling and carries its own workflow. A caller that is
no longer a template copy gets the template change three-way merged into
it (`git merge-file`, with the template the repo was stamped from as the
merge base). The PR is titled `factory-update to <version> (local edits
merged)` and its body diffs the current template against each merged
file, so the edits the repo keeps are in front of you at review time. A
textual merge can be clean and still wrong: read that diff before merging.

**Fallback: the `@claude` issue, for repos the stamp cannot reconcile.**
The deterministic path only applies mechanical transforms. If a repo has
a stamped file it cannot reconcile (a workflow whose local edits conflict
with the template change, or whose stamped-from template cannot be found
in history; an unparseable
`.claude/settings.json`; a CLAUDE.md with no marker block), or if the push
or PR creation is refused, propagation files the old `@claude` update
issue there instead, with the reason in the body. A refusal names the PAT
permission it most likely means is missing (Contents, Workflows, or Pull
requests), so the fix is in the report rather than in the run log. An
update issue left over from an earlier run is reused rather than
duplicated, and the reason this run fell back is reported alongside it. No
repo is left silently unprocessed, and the job summary lists every repo
with its outcome (changed / unchanged / fallback / current / ahead).

The dry run makes the same decisions in the same order, including the
already-open-issue lookup, so its report matches what a real run does. The
one thing it cannot decide is whether the push and the PR call are
permitted, and it says so instead of promising a PR.

Requirements in consumer repos (all standard): the stamped `claude.yml`
(so @claude can answer a fallback issue), the Claude GitHub App, and the
`CLAUDE_CODE_OAUTH_TOKEN` secret (`ANTHROPIC_API_KEY` on API-billing
forks — see [FORKING.md](FORKING.md#billing-subscription-or-api-key)).
Consumer repos carry **zero** propagation-specific config.

**Dry run before you trust it.** Run the workflow from the Actions tab
with `dry_run` checked (or `FACTORY_PROPAGATE_DRY_RUN=1 GH_TOKEN=...
python3 scripts/propagate.py` locally): it prints the per-repo plan, which
files each PR would carry, and which repos would fall back, without
writing anything anywhere.

### Recovering a drifted repo (rebaseline)

A repo whose local workflow edits conflict with a template change, or
whose stamped-from template cannot be found, is reported as a fallback by
every propagation and never catches up. The one-time
recovery is a manual dispatch with **rebaseline** checked (locally:
`FACTORY_PROPAGATE_REBASELINE=1`). Under it, a stamped file that cannot be
merged is overwritten with the current template instead of causing a
fallback; files that match or merge cleanly take the normal path untouched.

What you get: the PR is titled `factory-update to <version> (rebaseline)`
and its body carries the unified diff of every overwritten file, old against
new (truncated at 300 lines), so the local edits being dropped are in front
of you at review time. Read that diff before merging. Anything worth keeping
is re-applied on top of the PR, or belongs in plasmid's template so the
whole fleet gets it.

Rebaseline never happens on the scheduled or push trigger: discarding a
repo's local edits is an operator decision, and the script refuses the flag
on any event other than `workflow_dispatch`. Pair it with the dry run first
to see which files each repo would lose.

**Workflow files ride along now.** GitHub still blocks *App-token* pushes
that modify `.github/workflows/` (see
[SECURITY-MODEL.md](SECURITY-MODEL.md) invariant 3), which is why the
`@claude` fallback route still cannot deliver workflow changes and reports
their diff for a human instead. The propagation PAT is a different token
and carries Workflows: write, so the deterministic path delivers the whole
stamp, workflow files included. That is also why the PAT's repo list is
kept narrow.

## When to bump the plugin version

The version is the propagation trigger and comparison key, so it tracks
**template state only**: bump it when anything under
`plugins/factory/templates/` changes, and don't bump it for skill-,
workflow-job- or doc-only changes — skills and reusable workflows reach
every CI agent on their next run without a release, and a version bump
would file stamp-only update PRs in every repo for no delivered change.

This rule is enforced, not just documented. The **Version Guard**
workflow (`.github/workflows/version-guard.yml`) fails any PR whose diff
touches `plugins/factory/templates/**` without a version change in
`plugin.json` relative to the merge base; skill-only and doc-only PRs
pass untouched. The same check runs locally — `./scripts/validate.sh`
invokes `scripts/check-version-bump.sh`, which compares against
`origin/main` and skips gracefully when no merge base is derivable. To
run it standalone: `scripts/check-version-bump.sh [base-ref]`.

## How staleness is detected

`/factory-init` and `/factory-update` write a machine-readable stamp into
the CLAUDE.md standard block:

```
<!-- factory:version 0.5.0 -->
```

`factory-status` and the propagation workflow grep for that line and
compare against `plugins/factory/.claude-plugin/plugin.json` on the
marketplace's main. The comparison is **version-aware** (`sort -V`, not
string equality): stamped `<` latest is stale; stamped `==` latest is
current; stamped `>` latest is reported "ahead" and gets no update
(so a repo stamped from a newer testing branch is never downgraded).
Repos stamped before v0.5.0 have markers but no version line — they are
reported as "stamped, version unknown"; one `/factory-update` adds the
stamp.

## Fleet cost observability

The model-routing policy manages spend per task, but nothing aggregated it
across the fleet. `scripts/cost-report.sh` answers "what did the agents
cost this month?" using `gh` + `python3` only — no external service.

```bash
scripts/cost-report.sh                 # current month, authenticated gh owner
scripts/cost-report.sh --month 2026-06 # a specific month (UTC)
scripts/cost-report.sh --owner other-org --limit 200
```

It enumerates the owner's factory-stamped repos (the same `CLAUDE.md`
stamp detection the propagation workflow uses), lists that month's Claude
workflow runs, and pulls each run's `total_cost_usd` out of its run log
(the value the claude-code-action prints in its result JSON). Output is a
per-repo, per-workflow table with a grand total.

**It reports what it could not measure.** GitHub retains Actions logs for a
limited window (default ~90 days), so a run whose log has expired, is still
in progress, or never emitted a cost is counted as *unseen* and listed by
reason — never silently dropped or counted as zero. A month with all logs
expired prints an empty table with that explanation, which is expected.

**Suggested cadence:** run it on the **1st of each month for the month just
ended**, before that month's logs start aging out — the only way to capture
costs you would otherwise lose to the retention window. It is read-only and
safe to run ad hoc any time. There is no budget *alarm* yet; this is the
measurement layer an alarm would sit on.

## CI agent health

Never judge an @claude run by the green check — see the
`factory:ci-agent-ops` skill for health signals, the silent-failure
diagnosis order, and the smoke-test procedure. Seeded per repo as
`docs/memory/ci-claude-silent-failures.md`.

Two stamped guards automate what the skill describes, so a bad
`CLAUDE_CODE_OAUTH_TOKEN` no longer waits for a human to notice a
missing artifact:

- **`claude-smoke-test.yml`** — a weekly (off-minute cron) plus
  on-demand (`workflow_dispatch`) liveness probe. It runs a one-turn
  Haiku "pong" and fails red if the action's `execution_file` result
  message matches the dead-on-arrival signature (`is_error:true` /
  `num_turns:1` / `total_cost_usd:0`). Run it manually from the Actions
  tab right after any token / secret / App change.
- **Post-run assertions** in the responder and review jobs
  — after the action step, an assertion parses the same `execution_file`
  and fails on that exact three-way conjunction, so a dead token turns
  the very first affected run red instead of green. Honest failures
  (max-turns, push 403) already report red, so the conjunction is scoped
  to fire only on the silent case.

## Model transitions

When the model behind your agents changes — a new family ships, your plan's
top tier changes, or a workflow's pinned model is deprecated — skill behavior
can regress silently: the files didn't change, so nothing looks different
until an agent quietly stops following its process. Run this checklist the
day a transition happens:

1. **Tier 2 first** (free): `python3 scripts/run-evals.py`. Routing is
   model-independent, so this confirms the catalog itself is still coherent
   before you spend tokens.
2. **Targeted Tier 3** (tokens): `python3 scripts/run-evals.py --behavioral
   <skill>` for the skills whose failure is expensive — the CI-facing ones
   first (`release-flow`, `ci-agent-ops`). A new-model regression here means
   the skill's wording leaned on the old model's judgment: tighten the
   instructions until it passes, don't wait for a fleet incident.
3. **Re-check model pins.** The reusable workflows pin models by name
   (`reusable-claude.yml`, `reusable-claude-code-review.yml`); agent definitions pin tiers.
   Deprecated names fail loudly, but a *renamed cheaper tier* can leave
   judgment work under-modeled — review pins against the `model-routing`
   skill's policy. A changed workflow pin reaches the fleet at each repo's
   next run once it is on `main`, with no version bump; a changed agent
   pin travels with the plugin.
4. **Smoke the CI agent** per `factory:ci-agent-ops` — a model swap in the
   Action is exactly the kind of change its silent-failure modes love.

## Rolling back a bad skill, and pinning against one

Skills auto-propagate from `main` with no version gate (the skills row of
the five-channel table above). That trades a release step for a rollback
story. Here is the whole story, and the two opt-in pins (one for CI, one
for local and cloud sessions) that buy a repo stability if it wants it.

### A skill edit on main breaks CI agents — what do you run?

1. **Revert on `main`.** `main` is PR-guarded, so `git revert <sha>`, open
   a PR, and merge it (or push a one-file PR restoring the last-good skill).
   There is no tag to move and no release to cut — for this system the
   marketplace *is* `main`.
2. That is the entire action. Each environment re-converges on its own
   schedule (next table); you never touch consumer repos to fix a bad skill.

**Why revert-on-`main` is the fleet-wide lever for CI agents.** Each CI
job runs from a reusable workflow here, and that workflow installs the
plugin from a checkout of this repo at the commit it was called at. The
stamped callers say `@main`, so the skills a CI agent sees are `main` at
the moment its run starts, and a revert on `main` reaches every repo at
its next run. A repo that pinned its callers (next section) does not
follow the revert; it stays on its pin.

### A workflow change on main breaks CI agents

The same lever, for the same reason: every caller runs
`reusable-claude*.yml@main`, so the fix is a revert PR on `main` here, and
each repo is healthy again at its next run. A run already executing
finishes on the version it started with.

**Trying a workflow change before it is on `main`.** Push the change to
a branch here and point one repo's caller at it (`uses: ...@<branch>`).
That caller edit has to be merged to the repo's default branch first: the
action skips any run whose caller file differs from the default branch,
for manually started runs as well as pull requests. Put `@main` back
afterwards.

A repo that must not follow `main` pins its callers: replace `@main` in
the `uses:` lines of its three `claude*.yml` files with a commit SHA or a
tag of this repo. That repo then takes workflow changes only when someone
moves the pin, and `/factory-update` will show the pin as a local edit to
keep.

The pin covers the skills as well. The called workflow reads its own
repository and commit from the `job` context (`job.workflow_repository`,
`job.workflow_sha`), checks this repo out at that commit and hands the
checkout to the action as a local marketplace path. It has to go this
way round because the action's `plugin_marketplaces` input accepts a URL
only when it ends in `.git`, with no ref, but passes a local path through
(`claude-code-action`'s `base-action/src/install-plugins.ts`). The review
job's second plugin, `code-review`, comes from its own marketplace by URL
and is not pinned by this. The `job.workflow_*` values do not exist on
GitHub Enterprise Server, so the reusable workflows need github.com.

### Convergence time per environment

| Environment | How it fetches skills | Time to pick up the revert | In-flight work |
|---|---|---|---|
| `@claude` GitHub Action (CI agents) | checkout of this repo at the commit the reusable workflow was called at, then `marketplace add` + `plugin install` from that checkout at the start of **every** run, no cache | **Next `@claude` run** after the revert merges, for callers on `@main`. A repo with pinned callers stays on its pin | A run already executing keeps the bad skill until it ends |
| Claude Code **cloud** session | the stamped `SessionStart` hook refreshes the marketplace and reinstalls the plugin at **every** session start ([README § How it works](../README.md#how-it-works)) | **Next new session** after the revert merges. Nothing per account, and no version bump needed: the hook reinstalls, so a restored environment cannot keep an old copy. Its output is in `/tmp/factory-cloud-plugins.log` in the session | An open session keeps the bad skill for its whole lifetime |
| Claude Code **local** session | cached plugin, refreshed on `claude plugin update` or the periodic cache refresh | After `claude plugin update factory@<marketplace>` (or the next periodic refresh), **per machine** | An open session keeps the bad skill for its whole lifetime |

The fleet is healthy once the revert PR is merged **and** every environment
has turned over per the middle column. CI has no cache, so it is the
fastest to heal (next run); a machine with a long-lived local session is
the slowest. The floor is "merge the revert" — there is no faster lever
for CI, and nothing slower you must wait on beyond a machine's
`plugin update`.

### Pin local and cloud sessions to a known-good skills version (opt-in)

A repo that values stability over freshness can pin the marketplace source
to a **branch or tag** (a `ref`) in its committed `.claude/settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "plasmid": {
      "source": {
        "source": "github",
        "repo": "onurcelep/plasmid",
        "ref": "v0.5.0"
      }
    }
  }
}
```

A **marketplace** source supports `ref` (branch/tag) **but not `sha`** — an
exact-commit pin is a *plugin*-source capability, not a marketplace-source
one (docs: `https://docs.claude.com/en/docs/claude-code/plugin-marketplaces`,
"Marketplace sources vs plugin sources"). So pin `ref` to an **immutable
tag** you do not move or delete: a branch `ref` tracks that branch's tip,
and adding a `sha` here does nothing — it is silently ignored, and a
`sha`-only entry (no `ref`) resolves to the default branch, the opposite of
pinning. Rolling forward or back is a one-line edit to a different `ref`.
The pin **survives `/factory-update`**: the settings merge treats a
marketplace source's `ref` as repo-owned and never removes it
(`scripts/lib/factory_stamp.py merge-settings`, golden-tested).

**This entry covers local and cloud sessions; CI has its own pin.** A
cloud session ignores the marketplace entry itself, but the stamp carries
its `ref` into the cloud hook (`marketplace add <repo>#<ref>`), and a
cloud session started that way installs the plugin from that ref
(verified live, 2026-12-16). CI agents never read this file; they are
pinned by the `uses:` line of the callers
([above](#a-workflow-change-on-main-breaks-ci-agents)). A repo that wants
all three environments frozen sets both: the `ref` here and the same ref
on its three callers. Pinning stays opt-in. The stamped default follows
`main` everywhere, and keeping `main` known-good (the revert runbook
above) is the fleet-wide control.

**Why there is no `stable`-tag release channel by default.** Callers
could name a moving `stable` tag that is promoted from `main`
deliberately. Not chosen: it adds a promotion ritual and a tag that
freezes the whole fleet on old skills when nobody moves it, to hedge a
risk the revert runbook covers in one merge. A repo that wants the gate
can have it for itself by pinning.
