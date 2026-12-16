#!/usr/bin/env bash
# Validation suite for plasmid. Each block is a check; first failure exits 1.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $1" >&2; exit 1; }
ok()   { echo "ok: $1"; }

json_valid() { python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$1" 2>/dev/null; }

# --- Task 1: manifests ---
# The marketplace name and repo slug are derived, not hardcoded, so the
# suite validates any fork (see scripts/rebrand.sh) by checking cross-file
# consistency instead of owner-specific literals.
[ -f .claude-plugin/marketplace.json ] || fail "marketplace.json missing"
json_valid .claude-plugin/marketplace.json || fail "marketplace.json is not valid JSON"
MKT=$(python3 -c "import json; print(json.load(open('.claude-plugin/marketplace.json'))['name'])") \
  || fail "marketplace.json must have a name"
[ -n "$MKT" ] || fail "marketplace name must be non-empty"
[ "$MKT" != "factory" ] || fail "marketplace name must differ from the plugin name 'factory'"
grep -q '"name": "factory"' .claude-plugin/marketplace.json || fail "marketplace must list plugin 'factory'"
[ -f plugins/factory/.claude-plugin/plugin.json ] || fail "plugin.json missing"
json_valid plugins/factory/.claude-plugin/plugin.json || fail "plugin.json is not valid JSON"
ok "manifests (marketplace '$MKT')"

# --- Task 2: shared skills ---
for s in model-routing release-flow repo-memory ci-agent-ops factory-init factory-update factory-status; do
  f="plugins/factory/skills/$s/SKILL.md"
  [ -f "$f" ] || fail "$f missing"
  head -1 "$f" | grep -q '^---$' || fail "$f missing frontmatter"
  grep -q '^name: ' "$f" || fail "$f missing name field"
  grep -q '^description: ' "$f" || fail "$f missing description field"
done
ok "shared skills"

# --- Task 3: templates ---
T=plugins/factory/templates
# The three workflow templates are short callers; the jobs they run live in
# reusable workflows here. Content invariants are checked where the job is.
RW=.github/workflows
for f in claude.yml claude-code-review.yml claude-smoke-test.yml settings.json CLAUDE.md.tmpl AGENTS.md.tmpl MEMORY.md.tmpl ci-claude-silent-failures.md; do
  [ -f "$T/$f" ] || fail "$T/$f missing"
done
json_valid "$T/settings.json" || fail "settings.json template is not valid JSON"
SLUG=$(python3 -c "import json; print(json.load(open('$T/settings.json'))['extraKnownMarketplaces']['$MKT']['source']['repo'])" 2>/dev/null) \
  || fail "settings.json must wire marketplace '$MKT' to a github repo"
[ -n "$SLUG" ] || fail "settings.json marketplace '$MKT' must name a repo slug"
grep -q "\"factory@$MKT\": true" "$T/settings.json" || fail "settings.json must enable factory@$MKT"
# Cloud sessions install no plugins from this file's marketplace and plugin
# entries, so a SessionStart hook does it there. It has to be tagged (the
# stamp replaces tagged groups on update), limited to cloud sessions, unable
# to fail a session, and it must reinstall rather than update: the plugin
# version does not change with a skill edit, so an update would keep the copy
# a restored environment already holds.
HOOK=$(python3 -c "import json; print(' '.join(h['command'] for g in json.load(open('$T/settings.json'))['hooks']['SessionStart'] for h in g['hooks']))" 2>/dev/null) \
  || fail "settings.json must carry the SessionStart hook for cloud sessions"
case "$HOOK" in *'factory:cloud-plugins'*) ;; *) fail "the cloud hook must carry the factory:cloud-plugins tag" ;; esac
case "$HOOK" in *'"$CLAUDE_CODE_REMOTE" = "true" ] || exit 0'*) ;; *) fail "the cloud hook must do nothing outside cloud sessions" ;; esac
case "$HOOK" in *"marketplace add $SLUG;"*) ;; *) fail "the cloud hook must add the $SLUG marketplace" ;; esac
case "$HOOK" in *"marketplace update $MKT;"*) ;; *) fail "the cloud hook must refresh marketplace '$MKT'" ;; esac
case "$HOOK" in *"plugin uninstall factory@$MKT;"*"plugin install factory@$MKT;"*) ;; *) fail "the cloud hook must reinstall factory@$MKT (uninstall, then install)" ;; esac
case "$HOOK" in *'; exit 0') ;; *) fail "the cloud hook must end with exit 0 (it may never fail a session)" ;; esac
# The README sketches are generated: every .d2 source has its rendered .svg
# next to it, and the README shows it.
for d in docs/images/*.d2; do
  svg="${d%.d2}.svg"
  [ -s "$svg" ] || fail "$d has no rendered $svg (render command: first lines of the .d2 file)"
  grep -qF "($svg)" README.md || fail "README.md does not show $svg"
done
# factory@$MKT is the only structurally required plugin. Additional enabled
# plugins (the shipped template also enables superpowers as the author's
# default process layer) are allowed but intentionally not required by name,
# so a fork can drop or swap the process layer without patching this suite.
grep -qF '<!-- factory:standard:begin (managed by /factory-update — do not hand-edit) -->' "$T/CLAUDE.md.tmpl" || fail "CLAUDE.md.tmpl missing begin marker"
grep -qF '<!-- factory:standard:end -->' "$T/CLAUDE.md.tmpl" || fail "CLAUDE.md.tmpl missing end marker"
# Either credential is valid: CLAUDE_CODE_OAUTH_TOKEN (subscription, the
# shipped default) or ANTHROPIC_API_KEY (API-billing forks) — see
# docs/FORKING.md "Billing: subscription or API key".
grep -qE 'CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY' "$RW/reusable-claude.yml" || fail "claude.yml must wire an auth secret (CLAUDE_CODE_OAUTH_TOKEN or ANTHROPIC_API_KEY)"
# Models are a fork-class choice (docs/FORKING.md "Choosing your models"):
# the suite
# enforces the incident-earned invariants — every workflow pins a model
# explicitly and probe/responder runs are turn-capped — never the author's
# specific model names, so a fork can reroute models without patching this.
grep -qE -- '--model [^ '"'"']+' "$RW/reusable-claude.yml" || fail "claude.yml must pin a model explicitly (--model ...)"
grep -qE -- '--max-turns [0-9]+' "$RW/reusable-claude.yml" || fail "claude.yml must carry a turn cap (--max-turns N)"
grep -qE -- '--model [^ '"'"']+' "$RW/reusable-claude-code-review.yml" || fail "review workflow must pin a model explicitly (--model ...)"
grep -q 'cancel-in-progress: true' "$RW/reusable-claude-code-review.yml" || fail "review workflow must cancel superseded runs"
grep -q 'docs/memory' "$T/CLAUDE.md.tmpl" || fail "CLAUDE.md.tmpl standard block must point at docs/memory"
grep -q 'factory:version {{FACTORY_VERSION}}' "$T/CLAUDE.md.tmpl" || fail "CLAUDE.md.tmpl must carry the version stamp placeholder"
grep -q 'factory:repo-memory' "$T/MEMORY.md.tmpl" || fail "MEMORY.md.tmpl must reference the repo-memory skill"
grep -q 'ci-claude-silent-failures.md' "$T/MEMORY.md.tmpl" || fail "MEMORY.md.tmpl must index the seeded CI fact file"
grep -q 'factory:ci-agent-ops' "$T/ci-claude-silent-failures.md" || fail "seeded CI fact must point at the ci-agent-ops skill"
# Silent-failure detection (issue #17): a scheduled smoke test + post-run
# assertions on the dead-on-arrival signature. Both the scheduled probe and
# the assertion steps parse the action's documented `execution_file` output.
grep -qE -- '--model [^ '"'"']+' "$RW/reusable-claude-smoke-test.yml" || fail "smoke-test workflow must pin a model explicitly (--model ...)"
grep -qE -- '--max-turns [0-9]+' "$RW/reusable-claude-smoke-test.yml" || fail "smoke-test workflow must carry a turn cap (--max-turns N)"
grep -q 'cron:' "$T/claude-smoke-test.yml" || fail "smoke-test workflow must run on a schedule (off-minute cron)"
grep -q 'cancel-in-progress: true' "$RW/reusable-claude-smoke-test.yml" || fail "smoke-test workflow must use a concurrency group"
grep -q 'execution_file' "$RW/reusable-claude-smoke-test.yml" || fail "smoke-test workflow must assert on the action's execution_file output"
grep -q 'is_error' "$RW/reusable-claude-smoke-test.yml" || fail "smoke-test workflow must check the dead-on-arrival is_error signature"
grep -q 'execution_file' "$RW/reusable-claude.yml" || fail "claude.yml must assert on the action's execution_file output"
grep -q 'execution_file' "$RW/reusable-claude-code-review.yml" || fail "review workflow must assert on the action's execution_file output"
ok "templates"

# --- Task 4: factory-init skill ---
FI=plugins/factory/skills/factory-init/SKILL.md
[ -f "$FI" ] || fail "$FI missing"
grep -q 'CLAUDE_PLUGIN_ROOT' "$FI" || fail "factory-init must reference CLAUDE_PLUGIN_ROOT templates"
grep -qE 'CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY' "$FI" || fail "factory-init must mention the auth secret"
grep -qF 'factory:standard:begin' "$FI" || fail "factory-init must document the markers"
ok "factory-init skill"

# --- Task 5: factory-update skill ---
FU=plugins/factory/skills/factory-update/SKILL.md
[ -f "$FU" ] || fail "$FU missing"
grep -qF 'factory:standard:begin' "$FU" || fail "factory-update must document the markers"
grep -q 'never' "$FU" || fail "factory-update must state it never touches project content"
ok "factory-update skill"

# --- Dogfood: stamped workflow copies must match their templates ---
# plasmid consumes its own review workflow. Any workflow that shares a
# basename with a template must stay byte-identical to it, so templates/
# remains the single source of truth. Re-sync with:
#   cp plugins/factory/templates/<name> .github/workflows/<name>
for w in .github/workflows/*.yml; do
  t="$T/$(basename "$w")"
  [ -f "$t" ] || continue
  cmp -s "$t" "$w" || fail "$(basename "$w") drifted from its template — re-copy from $T"
done
ok "dogfooded workflows match templates"

# --- Callers: each template calls its reusable workflow ---
# A caller holds only what must stay per repository. It has to name the
# reusable workflow on this repository's default branch, pass the auth
# secret, and grant exactly the permissions the called job declares: fewer
# makes the run invalid, more widens the token for nothing.
perms() { grep -oE '^ +(contents|pull-requests|issues|id-token|actions): (read|write)' "$1" | sed 's/^ *//' | sort -u; }
for f in claude.yml claude-code-review.yml claude-smoke-test.yml; do
  r="$RW/reusable-$f"
  [ -f "$r" ] || fail "$r missing"
  grep -q '^  workflow_call:' "$r" || fail "$r must be triggered by workflow_call"
  grep -qE '^      (CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY):' "$r" || fail "$r must declare the auth secret it receives"
  grep -qF "uses: $SLUG/.github/workflows/reusable-$f@main" "$T/$f" || fail "$f template must call $SLUG/.github/workflows/reusable-$f@main"
  grep -qE '^      (CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY): \$\{\{ secrets\.' "$T/$f" || fail "$f template must pass the auth secret to the called workflow"
  grep -q 'runs-on:' "$T/$f" && fail "$f template must stay a caller (no job steps of its own)"
  [ "$(perms "$T/$f")" = "$(perms "$r")" ] || fail "$f template permissions must equal those of the job in $r"
done
ok "templates call the reusable workflows"

# --- Fix: workflows must self-load the factory plugin (Action ignores repo settings.json) ---
grep -q "factory@$MKT" "$RW/reusable-claude.yml" || fail "claude.yml template must load factory@$MKT via plugins input"
grep -q "factory@$MKT" "$RW/reusable-claude-code-review.yml" || fail "review template must load factory@$MKT via plugins input"
# The plugin comes from a checkout of this repository at the commit the
# reusable workflow was called at, so a caller's `@<ref>` pins the skills too.
# A marketplace URL here would follow the default branch whatever the caller
# pinned.
for f in claude.yml claude-code-review.yml; do
  r="$RW/reusable-$f"
  grep -q 'repository: ${{ job.workflow_repository }}' "$r" || fail "reusable-$f must check out its own repository (job.workflow_repository)"
  grep -q 'ref: ${{ job.workflow_sha }}' "$r" || fail "reusable-$f must check the marketplace out at the called commit (job.workflow_sha)"
  grep -q '${{ runner.temp }}/factory-marketplace' "$r" || fail "reusable-$f must install the plugin from the checked-out marketplace"
  grep -q "github.com/$SLUG" "$r" && fail "reusable-$f must not name the $SLUG marketplace by URL (a URL cannot be pinned)"
done
ok "workflow plugin self-loading (repo $SLUG)"

# --- Fix: agent workflows run subagents in the foreground ---
for f in claude.yml claude-code-review.yml; do
  grep -q '"CLAUDE_CODE_DISABLE_BACKGROUND_TASKS": "1"' "$RW/reusable-$f" || fail "$f template must disable background tasks via the settings input"
done
grep -q 'Async agent launched' "$RW/reusable-claude-code-review.yml" || fail "the posted-nothing report must name backgrounded subagents as a cause"
ok "agent workflows disable background subagents"
grep -q 'minimizeComment' "$RW/reusable-claude-code-review.yml" || fail "review template must collapse superseded review comments"
ok "review template collapses superseded reviews"

# --- Propagation + operations doc ---
PW=.github/workflows/factory-propagate.yml
PS=scripts/propagate.py
[ -f "$PW" ] || fail "factory-propagate.yml missing"
[ -f "$PS" ] || fail "scripts/propagate.py missing"
grep -q 'FACTORY_PROPAGATE_TOKEN' "$PW" || fail "propagate workflow must gate on FACTORY_PROPAGATE_TOKEN"
grep -q 'propagate.py' "$PW" || fail "propagate workflow must run scripts/propagate.py"
python3 -m py_compile "$PS" || fail "propagate.py has a syntax error"
grep -q 'factory:standard:begin' "$PS" || fail "propagation must detect the stamp marker"
grep -q 'factory:version' "$PS" || fail "propagation must read the version stamp"
# The stamping semantics have one home (golden-tested); propagation calls it.
grep -q 'import factory_stamp' "$PS" || fail "propagation must reuse scripts/lib/factory_stamp.py, not reimplement stamping"
grep -q 'dry.run' "$PS" || fail "propagation must offer a dry run (plan only, no writes)"
# Rebaseline discards a consumer's local edits, so it stays an operator
# decision: dispatch-only in the script, and reviewable as a diff in the PR.
grep -q 'FACTORY_PROPAGATE_REBASELINE' "$PS" || fail "propagation must gate rebaselining on FACTORY_PROPAGATE_REBASELINE"
grep -q 'FACTORY_PROPAGATE_REBASELINE' "$PW" || fail "propagate workflow must pass the rebaseline input through"
grep -q 'workflow_dispatch' "$PS" || fail "propagation must refuse rebaselining outside a manual workflow_dispatch"
grep -q 'rebaseline' docs/OPERATIONS.md || fail "OPERATIONS.md must document the rebaseline recovery path"
# A leftover issue must not pre-empt the PR route: the lookup belongs to the
# fallback path, which both modes reach through one function.
grep -q 'def fallback_detail' "$PS" || fail "propagation must decide the fallback the same way in dry and real runs"
grep -q 'def permission_hint' "$PS" || fail "propagation must name the PAT permission a refusal points at"
# Invariant 2 (docs/SECURITY-MODEL.md): merge is the one irreversible step and
# it is always a human's. Propagation opens PRs; it never merges one.
grep -qE '"merge"|--auto|gh pr merge' "$PS" && fail "propagation must never merge a PR (SECURITY-MODEL invariant 2)"
[ -f docs/OPERATIONS.md ] || fail "docs/OPERATIONS.md missing"
grep -q 'factory-propagate' docs/OPERATIONS.md || fail "OPERATIONS.md must document propagation setup"
grep -q 'FACTORY_PROPAGATE_TOKEN' docs/OPERATIONS.md || fail "OPERATIONS.md must document the propagation token"
# The PAT scopes are the propagation trust boundary: they must be stated where
# the operator creates the token, and held to account in the security model.
for scope in 'Contents: write' 'Pull requests: write' 'Workflows: write'; do
  grep -qF "$scope" docs/OPERATIONS.md || fail "OPERATIONS.md must state the propagation PAT scope '$scope'"
done
grep -q 'factory-update/' docs/SECURITY-MODEL.md || fail "SECURITY-MODEL.md must describe the propagation branch/PR path"
ok "propagation + operations doc"

# --- Stamping semantics: golden-file behavioural tests ---
# validate.sh above checks file presence and string content; this asserts the
# init/update transforms still behave. The reference implementation encodes the
# mechanical stamping semantics; a skill-prose edit that changes them fails here.
[ -f scripts/test-stamping.sh ] || fail "scripts/test-stamping.sh missing"
bash scripts/test-stamping.sh || fail "stamping golden-file tests failed (see output above)"
ok "stamping semantics (golden-file tests)"

# --- Version-bump guard: template changes require a plugin.json version bump ---
# CI enforces this on PRs via .github/workflows/version-guard.yml; the same
# script runs here so a local ./scripts/validate.sh catches it before push.
# It skips gracefully when no merge base is derivable (e.g. fresh clone).
[ -x scripts/check-version-bump.sh ] || fail "scripts/check-version-bump.sh missing or not executable"
[ -f .github/workflows/version-guard.yml ] || fail "version-guard.yml missing"
grep -q 'check-version-bump.sh' .github/workflows/version-guard.yml || fail "version-guard.yml must invoke check-version-bump.sh"
scripts/check-version-bump.sh || fail "template change without a version bump (see message above)"
ok "version-bump guard"

# --- Skills channel pin/rollback story (issue #16) ---
# The skills channel auto-propagates from main with no version gate, so the
# rollback runbook + per-environment convergence table + the opt-in consumer
# pin are the whole safety story — they must not silently disappear.
grep -q 'Rolling back a bad skill' docs/OPERATIONS.md || fail "OPERATIONS.md must carry the skill-rollback runbook"
grep -q 'Convergence time per environment' docs/OPERATIONS.md || fail "OPERATIONS.md must document per-environment convergence for a skill rollback"
grep -q 'extraKnownMarketplaces' docs/OPERATIONS.md || fail "OPERATIONS.md must document the opt-in consumer pin (extraKnownMarketplaces ref)"
ok "skills channel pin/rollback story"

# --- Security model doc + cost report ---
[ -f docs/SECURITY-MODEL.md ] || fail "docs/SECURITY-MODEL.md missing"
grep -q 'SECURITY-MODEL.md' docs/DECISIONS.md || fail "decisions table must link SECURITY-MODEL.md"
[ -f scripts/cost-report.sh ] || fail "scripts/cost-report.sh missing"
bash -n scripts/cost-report.sh || fail "scripts/cost-report.sh has a syntax error"
grep -q 'total_cost_usd' scripts/cost-report.sh || fail "cost-report.sh must extract total_cost_usd"
ok "security model doc + cost report"

# --- Plugin agents: routed agent definitions carry the model-routing pins ---
for a in factory-implementer factory-reviewer factory-researcher; do
  f="plugins/factory/agents/$a.md"
  [ -f "$f" ] || fail "$f missing"
  head -1 "$f" | grep -q '^---$' || fail "$f missing frontmatter"
  grep -q '^name: ' "$f" || fail "$f missing name field"
  grep -q '^description: ' "$f" || fail "$f missing description field"
  grep -q '^model: ' "$f" || fail "$f missing model pin (the whole point)"
done
# Which tier each agent pins is a fork-class choice (docs/FORKING.md
# "Choosing your models"); the loop above already enforces that every agent
# pins one.
grep -q 'factory-implementer' plugins/factory/skills/model-routing/SKILL.md || fail "model-routing skill must reference the shipped agents"
ok "plugin agents (routing pins)"

# --- Plugin hooks: protect-main guard ---
json_valid plugins/factory/hooks/hooks.json || fail "hooks.json is not valid JSON"
grep -q 'protect-main.sh' plugins/factory/hooks/hooks.json || fail "hooks.json must wire protect-main.sh"
[ -x plugins/factory/hooks/protect-main.sh ] || fail "protect-main.sh missing or not executable"
bash -n plugins/factory/hooks/protect-main.sh || fail "protect-main.sh has bash syntax errors"
grep -q 'FACTORY_ALLOW_MAIN_PUSH' plugins/factory/hooks/protect-main.sh || fail "protect-main.sh must carry the escape hatch"
grep -q 'factory:standard:begin' plugins/factory/hooks/protect-main.sh || fail "protect-main.sh must scope itself to stamped repos"
ok "plugin hooks (protect-main)"

# --- Round-2 wiring: sticky review comment, init canary, decisions rows ---
grep -q 'use_sticky_comment: true' "$RW/reusable-claude-code-review.yml" || fail "review template must use a sticky comment"
grep -q 'Init canary' .github/prompts/frontier-audit.md || fail "frontier-audit prompt must carry the init canary"
# A merged/released claim decides whether the fleet adopts something, so the
# prompt must require the API field, not a date read off a PR page.
grep -q 'merged_at' .github/prompts/frontier-audit.md || fail "frontier-audit prompt must require merged/merged_at (or a tag) as merge evidence"
grep -q 'proposed upstream, not merged' .github/prompts/frontier-audit.md || fail "frontier-audit prompt must define the unverifiable-claim wording"
grep -q 'claude-smoke-test' docs/DECISIONS.md || fail "decisions table must cover the smoke test"
grep -q 'factory_stamp.py' docs/DECISIONS.md || fail "decisions table must cover the golden tests"
grep -q 'version-guard' docs/DECISIONS.md || fail "decisions table must cover the version guard"
ok "round-2 wiring (sticky review, canary, decisions rows)"

# --- CI self-reporting: failing runs explain themselves ---
for f in claude.yml claude-code-review.yml claude-smoke-test.yml; do
  grep -q 'factory:ci-self-report' "$RW/reusable-$f" || fail "$f must carry the self-report mechanism"
done
grep -q 'pull-requests: write' "$RW/reusable-claude-code-review.yml" || fail "review template needs pull-requests:write for the self-report comment (PR comments use this scope, not issues:write)"
grep -q 'issues: write' "$RW/reusable-claude-smoke-test.yml" || fail "smoke template needs issues:write for the health issue"
grep -q 'anti-tamper' "$RW/reusable-claude-code-review.yml" || fail "review assertion must discriminate the anti-tamper skip"
# The skip is the action working as designed, so it reports green with a
# notice; red on this step must keep meaning "something is wrong".
grep -q '::notice::Review skipped' "$RW/reusable-claude-code-review.yml" || fail "review assertion must report the anti-tamper skip green (::notice), not red"
grep -q '::error::Anti-tamper' "$RW/reusable-claude-code-review.yml" && fail "the anti-tamper skip must not emit ::error; a red that means 'nothing is wrong' erodes the signal"
for sig in '::error::Silent failure' '::error::Dead-on-arrival' '::error::Review produced no posted artifact'; do
  grep -qF "$sig" "$RW/reusable-claude-code-review.yml" || fail "review assertion lost a genuine red case: $sig"
done
grep -q 'Self-reports' plugins/factory/skills/ci-agent-ops/SKILL.md || fail "ci-agent-ops must document the self-reports"
ok "CI self-reporting"

# --- Review eligibility: the workflow decides, the agent does not ---
# /code-review opens with a gate that stops without posting on PRs it reads as
# automated or trivially correct. A propagation PR announces itself as exactly
# that in its own body, so the gate fires, nothing is posted, and the artifact
# assertion turns a healthy run red. The job's `if:` is the only eligibility
# decision this workflow delegates; the prompt has to say so.
grep -q 'eligibility gate' "$RW/reusable-claude-code-review.yml" || fail "review prompt must override /code-review's eligibility gate (a declined review posts nothing and the artifact assertion turns it red)"
# Blocked from posting and chose not to post are the same symptom with opposite
# fixes; a report that names only one sends the operator at the wrong thing.
grep -q 'Zero denials' "$RW/reusable-claude-code-review.yml" || fail "the posted-nothing report must tell zero denials (agent declined) apart from denials (agent blocked)"
ok "review eligibility override"

# --- Role contracts: instructions × permissions must reconcile ---
# Incident 2026-07-12: a change-agent gate in CLAUDE.md sent the read-only
# reviewer into 56 permission denials and it posted no review under a green
# check. Instructions that command actions must scope themselves by role,
# and load-bearing allowlists must stay scoped (docs/SECURITY-MODEL.md
# "Role contracts").
grep -q 'Scope by role' CLAUDE.md || fail "CLAUDE.md must scope its gates by agent role (read-only agents cannot run them)"
grep -q 'Role contracts' docs/SECURITY-MODEL.md || fail "SECURITY-MODEL.md must document the role contracts"
FA=.github/workflows/frontier-audit.yml
grep -q -- '--allowedTools' "$FA" || fail "frontier-audit must pin a scoped --allowedTools (load-bearing: SECURITY-MODEL.md)"
if grep -o -- '--allowedTools [^ ]*' "$FA" | tr ' ,' '\n\n' | grep -qx 'Bash'; then
  fail "frontier-audit must not allow bare Bash (WebFetch + push rights job)"
fi
# The reviewer reads an untrusted diff and holds no contents write. Its
# allowlist must cover diff inspection + posting and stop there: bare Bash or
# Bash(gh:*) would hand it gh api, which no prefix can pin to one endpoint.
RA=$(grep -o -- '--allowedTools "[^"]*"' "$RW/reusable-claude-code-review.yml" | sed 's/^--allowedTools "//; s/"$//')
[ -n "$RA" ] || fail "review workflow must pin a scoped --allowedTools (load-bearing: SECURITY-MODEL.md)"
if printf '%s' "$RA" | tr ',' '\n' | grep -qxE 'Bash|Bash\(gh:\*\)'; then
  fail "review allowlist must stay scoped: no bare Bash, no Bash(gh:*)"
fi
# In prompt runs the action installs its inline-comment MCP server only when the
# allowlist names it; code-review --comment posts every finding through it.
printf '%s' "$RA" | tr ',' '\n' | grep -qx 'mcp__github_inline_comment__create_inline_comment' \
  || fail "review allowlist must name mcp__github_inline_comment__create_inline_comment (findings have no inline path without it)"
# Since claude-code-action v1.0.273 sessions start in auto mode, where an
# allowlist is advisory; only an explicit default permission mode keeps it a bound.
grep -q -- "claude_args: '[^']*--permission-mode default" "$RW/reusable-claude-code-review.yml" \
  || fail "review workflow must pin --permission-mode default (auto mode makes --allowedTools advisory)"
grep -q -- '--permission-mode default' "$FA" \
  || fail "frontier-audit must pin --permission-mode default (auto mode makes --allowedTools advisory)"
grep -q '"role": "readonly"' evals/cases/release-flow.json || fail "cross-role behavioral eval missing (release-flow role: readonly)"
ok "role contracts"

# --- Docs map: the navigation layer must stay wired ---
# Each audience has one entry door; these checks keep the doors linked so
# a new doc or a rename can't silently orphan part of the map.
[ -f docs/WORKING.md ] || fail "docs/WORKING.md missing"
[ -f CONTRIBUTING.md ] || fail "CONTRIBUTING.md missing"
# No orphan docs: every top-level doc must be reachable from the hub's
# "Where to go" table — a new or renamed doc that isn't wired in fails here.
for d in docs/*.md; do
  grep -qF "$d" README.md || fail "README 'Where to go' must link $d (no orphan docs)"
done
grep -q 'CONTRIBUTING.md' README.md || fail "README must link CONTRIBUTING.md (Where to go)"
# Agent entry point: the repo's own CLAUDE.md orients agents working here.
[ -f CLAUDE.md ] || fail "CLAUDE.md (agent entry point) missing"
grep -q 'validate.sh' CLAUDE.md || fail "CLAUDE.md must point agents at validate.sh"
grep -q 'CONTRIBUTING.md' CLAUDE.md || fail "CLAUDE.md must point agents at CONTRIBUTING.md"
grep -q 'WORKING.md' docs/OPERATIONS.md || fail "OPERATIONS.md must cross-link its WORKING.md pair"
grep -q 'OPERATIONS.md' docs/WORKING.md || fail "WORKING.md must cross-link its OPERATIONS.md pair"
grep -q 'evals/cases' CONTRIBUTING.md || fail "CONTRIBUTING must state the eval-case-per-skill rule"
grep -q 'validate.sh' CONTRIBUTING.md || fail "CONTRIBUTING must require validate.sh before pushing"
ok "docs map"

# --- Skill evals: unit tests + Tier 2 trigger/routing (deterministic, no tokens) ---
python3 -m unittest discover -s tests -q || fail "eval runner unit tests failed"
python3 scripts/run-evals.py || fail "skill evals (tier 2) failed"
ok "skill evals (tier 2)"

echo "ALL CHECKS PASSED"
