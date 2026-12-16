# plasmid

Set up AI coding agents once, for all your repositories.

Workflows, rules and skills come from one place. A fix reaches every
repository on its own or as a pull request you merge, and a run that was
green but did nothing is reported. Works with Claude Code and GitHub.

This repo is three things at once: a Claude Code **plugin marketplace**
(shared skills), a **template source** (settings, CLAUDE.md and short
workflow callers stamped into each repo) and the home of the **reusable
workflows** those callers run.

The name: a plasmid is a small ring of DNA that bacteria pass to each
other, giving the receiver a new ability. Formerly `ai-factory`.

## Why

![Before and after. Without plasmid every repository carries its own copy of the workflows, rules and agent setup, and a fix is made once per repository. With it there is one source: a fix is made once and reaches every repository](docs/images/plasmid-why.svg)

A stamped repo gets you, in plain terms:

- **An AI teammate you assign work through GitHub** — open an issue, tag
  `@claude`, review the PR it hands back. It can never touch `main`.
- **Every pull request reviewed automatically** by a strong model before
  you look at it.
- **Agents that know your project** — local, cloud, and CI sessions all
  follow the same committed rules (`CLAUDE.md`) and share the same
  committed memory (`docs/memory/`).
- **A setup that maintains itself** — one command to stamp, one to audit,
  and updates arrive fleet-wide as ready-to-merge PRs.

None of the mechanism is secret sauce — it composes official Claude Code
features. What this repo adds is a **maintained, opinionated, tested
implementation**: every default has a written reason
([docs/DECISIONS.md](docs/DECISIONS.md)), the skills are guarded by their
own [eval suite](evals/README.md), and `rebrand.sh` turns a fork into
*your* standard in one command. You are not adopting a framework; you are
forking a working setup with its reasoning attached.

Marketplace **`plasmid`** · plugin **`factory`** · public on purpose (remote
marketplace fetches need no token; nothing here ever contains a secret).

## Where to go

| You want to… | Read |
|---|---|
| Stamp your first repo | [Quick start](#quick-start) + [Prerequisites](#prerequisites) |
| Understand how the pieces fit | [How it works](#how-it-works), below |
| Work effectively in a stamped repo — which agent surface for which task, the habits that compound | [docs/WORKING.md](docs/WORKING.md) |
| Maintain the fleet — updates, propagation, versions, cost, rollback | [docs/OPERATIONS.md](docs/OPERATIONS.md) |
| Fork it — rebrand, process layer, billing, model choices | [docs/FORKING.md](docs/FORKING.md) |
| See every default and its reason | [docs/DECISIONS.md](docs/DECISIONS.md) |
| Change skills or templates — here or in your fork | [CONTRIBUTING.md](CONTRIBUTING.md) + [evals/README.md](evals/README.md) |
| Check the trust boundaries | [docs/SECURITY-MODEL.md](docs/SECURITY-MODEL.md) |

## Quick start

```bash
# one-time, per machine
claude  →  /plugin marketplace add onurcelep/plasmid
claude plugin install factory@plasmid

# one-time, per claude.ai account — only for your process layer in cloud
# sessions (factory installs itself there, from the stamped repo)
claude.ai/customize/plugins  →  enable superpowers

# per repo
cd my-project && git init
claude  →  /factory-init      # stamps everything, prints the manual steps

# after templates change in plasmid
claude  →  /factory-update    # per repo — or enable auto-propagation
claude  →  /factory-status    # fleet check: which repos are stale
```

`/factory-init` stamps the `@claude` workflow callers, `.claude/settings.json`
plugin wiring (with the hook that installs the plugin in cloud sessions),
a marker-fenced `CLAUDE.md`, `AGENTS.md`, and a
`docs/memory/` index — then prints the two steps it cannot do for you
(install the [Claude GitHub App](https://github.com/apps/claude), set the
auth secret). It is idempotent and never overwrites existing content
silently. Day-2 operations live in
[docs/OPERATIONS.md](docs/OPERATIONS.md).

## Prerequisites

`/factory-init` checks all of these in its preflight and prints the fix
for anything missing — reading ahead just saves the round trip.

| Requirement | Why | Verify |
|---|---|---|
| [Claude Code](https://claude.com/claude-code) CLI, logged in | runs the skills; installs the plugins at session start | `claude --version` |
| A Claude subscription able to mint an OAuth token — or an API key, see [billing](docs/FORKING.md#billing-subscription-or-api-key) | the `@claude` workflows authenticate with the `CLAUDE_CODE_OAUTH_TOKEN` secret (API-key forks: `ANTHROPIC_API_KEY`) | `claude setup-token` |
| `git` + a GitHub-hosted target repo | the workflows are GitHub Actions; the marketplace is fetched from GitHub | `git remote -v` |
| `gh` CLI, authenticated | `/factory-init`'s preflight and `gh secret set` | `gh auth status` |
| Claude GitHub App installed on the target repo or org | lets the Actions react to `@claude` mentions and PRs | https://github.com/apps/claude |
| `bash` + `python3` | only for hacking on this repo itself (`validate.sh`, `rebrand.sh`) | `python3 --version` |

## How it works

![Flow from plasmid to a repository and its agents: templates are stamped into the repository and updated by pull request, workflow jobs and skills go straight to the agents at every run or session start, agents read the repository's rules and memory and hand back pull requests that a human merges](docs/images/plasmid-system.svg)

Three layers with different update semantics:

| Layer | Lives in | Update model |
|---|---|---|
| Skills — `factory-init`, `factory-update`, `factory-status`, `model-routing`, `release-flow`, `repo-memory`, `ci-agent-ops` | `plugins/factory/skills/` | **automatic** — CI runs and cloud sessions install the current version at every start; a local machine after its plugin update |
| Workflow jobs — the `@claude` responder, the PR review, the smoke test | `.github/workflows/reusable-claude*.yml` | **automatic** — each repo's caller runs the version on `main` here at its next run |
| Stamped files — the workflow callers, `.claude/settings.json`, `CLAUDE.md`, `AGENTS.md`, `docs/memory/MEMORY.md` | `plugins/factory/templates/` | **snapshot** — frozen per repo until you run `/factory-update` there |

CLAUDE.md is the contract between the automatic layers and the snapshot: `/factory-update` rewrites only
the marker-fenced standard block, and the `## Project` section — the
repo's own rules and hard-won knowledge — is never touched.

Config reaches each environment by a different road, because remote agents
never see `~/.claude`, a cloud session **installs no plugins from the
marketplace and plugin entries in the repo's `.claude/settings.json`** but
does run its hooks (verified live, 2026-12-16), and the `@claude`
Action **strips that file** altogether (verified live, 2026-07-08):

![How each part of plasmid reaches a stamped repository: skills and workflow jobs on their own, stamped files as a pull request, the repository's own content never](docs/images/plasmid-updates.svg)

How the plugin gets installed in each place:

- **Local session:** from the marketplace and plugin entries in the
  repo's `.claude/settings.json`.
- **Cloud session:** by a `SessionStart` hook in that same file, which
  adds the marketplace and reinstalls `factory`. The file's own plugin
  entries install nothing there.
- **`@claude` GitHub Action:** by the reusable workflow the repo's
  `claude*.yml` calls. It checks plasmid out at the called commit and
  installs the plugin from that checkout.

All three read the same `CLAUDE.md`: the standard block plus the repo's
own `## Project` section.

The hook runs at the start of every cloud session and reinstalls `factory`
from the marketplace's current state, so nobody sets anything up per
account for it and a skill change is there at the next session. A repo
can hold any of the three roads on a fixed version
([OPERATIONS.md](docs/OPERATIONS.md#rolling-back-a-bad-skill-and-pinning-against-one)). Other
plugins the file enables, such as the process layer, are not installed by
the hook: a cloud session has them only if they are enabled on the user's
claude.ai account.

The skills themselves are tested, not assumed: trigger/routing evals gate
every PR, and behavioral evals verify that an agent *following* a skill
actually behaves as promised — details in
[evals/README.md](evals/README.md).

## Repo layout

```
plasmid/
├── plugins/factory/        # everything agents receive: skills (auto-updating),
│                           #   templates (version-gated snapshots), routed
│                           #   agents, protect-main hook
├── evals/                  # skill eval suite — cases + docs
├── tests/                  # unit tests + stamping fixtures
├── docs/                   # one doc per question — see "Where to go" above;
│                           #   images/ holds the README sketches and their D2 sources
├── scripts/                # validate.sh, run-evals.py, propagate.py, rebrand.sh,
│                           #   cost-report.sh
├── .github/workflows/      # the reusable workflows every repo calls, plus
│                           #   this repo's CI: validate, version-guard,
│                           #   propagation, frontier audit, dogfooded callers
├── CLAUDE.md               # agent entry point for working on this repo
└── CONTRIBUTING.md         # the rules validate.sh enforces, explained
```

Changing the standard — which layer to touch, what must pass, when to
bump the version: [CONTRIBUTING.md](CONTRIBUTING.md).
