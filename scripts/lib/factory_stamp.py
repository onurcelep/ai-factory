#!/usr/bin/env python3
"""Reference implementation of plasmid's *mechanical* stamping semantics.

The /factory-init and /factory-update skills are natural-language programs run
by an LLM. Their prose describes several purely mechanical transforms that must
be byte-exact and identical on every run. This module encodes those transforms
as executable truth so a skill-prose edit that changes behaviour is caught by
scripts/test-stamping.sh (golden-file diffs), and so the skills can point at a
reference instead of only prose.

It deliberately covers ONLY the mechanical parts — it does not decide build
commands, inspect repos, talk to a git repository or gh, or generate prose.
Those judgement calls stay with the skill/LLM. (`merge-workflow` shells out to
`git merge-file`, which merges three plain files and reads no repository.)

Transforms:
  init-claude    Stamp CLAUDE.md (the three cases from factory-init step 4).
  update-splice  Replace the marker-fenced standard block (factory-update step 4).
  merge-settings Merge the template's marketplace + plugin wiring into an
                 existing .claude/settings.json, preserving repo-owned keys.
  merge-workflow Three-way merge a template change into a workflow file that
                 carries repo-owned edits.

Every transform is a pure function of its inputs and is idempotent: applying it
to its own output is a no-op. scripts/test-stamping.sh asserts that too.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

# The markers are a hard contract shared with the templates and both skills.
# Verbatim, including the em dash.
BEGIN = "<!-- factory:standard:begin (managed by /factory-update — do not hand-edit) -->"
END = "<!-- factory:standard:end -->"

HEADING = re.compile(r"^(#{1,6})(\s|$)")
FENCE = re.compile(r"^(```|~~~)")


def render(template: str, project_name: str, version: str, project_content: str) -> str:
    """Fill the template placeholders. Pure string substitution."""
    return (
        template.replace("{{PROJECT_NAME}}", project_name)
        .replace("{{FACTORY_VERSION}}", version)
        .replace("{{PROJECT_CONTENT}}", project_content)
    )


def demote(content: str) -> str:
    """Drop the old file's H1 title line and demote every remaining heading by
    one level, so the moved content becomes a valid subsection of `## Project`.

    Heading text and body stay byte-identical — only leading `#` markers and the
    single dropped H1 line change. `#` lines inside fenced code blocks are body,
    not headings, and are left untouched.
    """
    out = []
    in_fence = False
    dropped_h1 = False
    for line in content.split("\n"):
        if FENCE.match(line.lstrip()):
            in_fence = not in_fence
            out.append(line)
            continue
        if not in_fence:
            m = HEADING.match(line)
            if m:
                if m.group(1) == "#" and not dropped_h1:
                    dropped_h1 = True
                    continue  # drop the H1 title line entirely
                out.append("#" + line)  # demote by one level
                continue
        out.append(line)
    return "\n".join(out)


def init_claude(template: str, project_name: str, version: str,
                existing: str | None, project_content: str) -> str:
    """Stamp CLAUDE.md. The three cases from factory-init step 4."""
    if existing is not None and BEGIN in existing:
        # Markers already present -> already initialized; touch nothing.
        return existing
    if existing is None:
        # No CLAUDE.md -> render with a starter project skeleton.
        return render(template, project_name, version, project_content)
    # Exists without markers -> move the whole file under `## Project`,
    # demoted, and render the standard block above it.
    return render(template, project_name, version, demote(existing))


def extract_block(template: str, version: str) -> str:
    """The marker-fenced block from the template, version placeholder filled."""
    b = template.index(BEGIN)
    e = template.index(END) + len(END)
    return template[b:e].replace("{{FACTORY_VERSION}}", version)


def update_splice(target: str, template: str, version: str) -> str:
    """Replace the text between (and including) the markers in `target` with the
    refreshed block. Everything outside the markers is preserved byte-for-byte.
    """
    if BEGIN not in target or END not in target:
        raise ValueError("target has no marker-fenced block; run /factory-init first")
    block = extract_block(template, version)
    b = target.index(BEGIN)
    e = target.index(END) + len(END)
    return target[:b] + block + target[e:]


def merge_settings(target: dict, template: dict) -> dict:
    """Ensure the template's marketplace + plugin wiring is present and current,
    preserving every other repo-owned key and entry. Template values win for the
    keys it owns; repo-added entries in those maps survive.

    Exception: a repo's `ref` pin on a marketplace source is repo-owned (the
    stability opt-in documented in docs/OPERATIONS.md) — the template must not
    un-pin it on update. A marketplace source honors `ref` (branch/tag) but not
    `sha` (an exact-commit pin is a plugin-source capability), so a stray `sha`
    a repo may have added is preserved defensively but has no effect. Template
    wins for everything else in the entry.
    """
    _drop_superseded_marketplaces(target, template)
    for key in ("extraKnownMarketplaces", "enabledPlugins"):
        merged = dict(target.get(key, {}))
        for name, entry in template.get(key, {}).items():
            if (key == "extraKnownMarketplaces"
                    and isinstance(entry, dict)
                    and isinstance(merged.get(name), dict)):
                pin = {k: v for k, v in merged[name].get("source", {}).items()
                       if k in ("ref", "sha")}
                entry = dict(entry)
                entry["source"] = {**entry.get("source", {}), **pin}
            merged[name] = entry
        target[key] = merged

    # Hooks: the template owns only the groups it tags; every other hook the
    # repo configured stays, in place, ahead of the template's.
    for event, groups in template.get("hooks", {}).items():
        hooks = dict(target.get("hooks", {}))
        kept = [g for g in hooks.get(event, []) if not _is_factory_hook(g)]
        hooks[event] = kept + [
            _pin_hook(g, target["extraKnownMarketplaces"]) for g in groups]
        target["hooks"] = hooks
    return target


def _drop_superseded_marketplaces(target: dict, template: dict) -> None:
    """Remove the plugin's entry under a marketplace name the template no
    longer uses, as left behind when the marketplace is renamed. Two enabled
    plugins of the same name collide, so the template's entry has to be the
    only one. The old marketplace entry goes with it unless another enabled
    plugin still comes from it, and a `ref` pin it carried moves to the
    template's marketplace, because the pin is the repo's choice.
    """
    current = {k for k in template.get("enabledPlugins", {})}
    plugins = target.get("enabledPlugins", {})
    markets = target.get("extraKnownMarketplaces", {})
    for key in [k for k in plugins if k not in current]:
        name, _, market = key.partition("@")
        new = [c.partition("@")[2] for c in current
               if c.partition("@")[0] == name]
        if not new:
            continue  # not a plugin the template ships; repo-owned
        del plugins[key]
        if any(k.endswith("@" + market) for k in plugins):
            continue
        old = markets.pop(market, None)
        pin = {k: v for k, v in (old or {}).get("source", {}).items()
               if k in ("ref", "sha")} if isinstance(old, dict) else {}
        if pin and new[0] not in markets:
            entry = json.loads(json.dumps(
                template.get("extraKnownMarketplaces", {}).get(new[0], {})))
            entry["source"] = {**entry.get("source", {}), **pin}
            markets[new[0]] = entry


# Marks a hook group as template-owned, so an update replaces it instead of
# appending a second copy. It is a shell no-op at the start of the command.
HOOK_TAG = "factory:cloud-plugins"


def _is_factory_hook(group) -> bool:
    return isinstance(group, dict) and any(
        isinstance(h, dict) and HOOK_TAG in str(h.get("command", ""))
        for h in group.get("hooks", []))


def _pin_hook(group: dict, marketplaces: dict) -> dict:
    """Carry a repo's marketplace `ref` pin into the hook that adds the
    marketplace in cloud sessions, so the pin holds there as it does locally.
    """
    group = json.loads(json.dumps(group))  # deep copy; the template is reused
    for entry in marketplaces.values():
        source = entry.get("source", {}) if isinstance(entry, dict) else {}
        repo, ref = source.get("repo"), source.get("ref")
        if not (repo and ref):
            continue
        pattern = re.compile(
            r"(marketplace add %s)(?![\w./#-])" % re.escape(repo))
        for h in group.get("hooks", []):
            if isinstance(h, dict) and isinstance(h.get("command"), str):
                h["command"] = pattern.sub(lambda m: f"{m.group(1)}#{ref}",
                                           h["command"])
    return group


def merge_workflow(base: str, ours: str, theirs: str) -> tuple[str, bool]:
    """Three-way merge of a stamped workflow file: apply the template's change
    (`base` -> `theirs`) to the repo's copy (`ours`), keeping the repo's edits.

    `base` must be the template the repo's copy was stamped from. Returns
    (text, clean). When the two sides changed the same lines, `clean` is False
    and `text` carries conflict markers: it is for a human to resolve, never to
    write to a repo as-is.

    Idempotent: with the result as `ours` and `theirs` as the new `base`, the
    merge returns the result unchanged.
    """
    with tempfile.TemporaryDirectory(prefix="factory-merge-") as tmp:
        paths = []
        for name, content in (("ours", ours), ("base", base), ("theirs", theirs)):
            path = os.path.join(tmp, name)
            # Bytes, so line endings reach the merge exactly as given.
            with open(path, "wb") as f:
                f.write(content.encode("utf-8"))
            paths.append(path)
        try:
            result = subprocess.run(
                ["git", "merge-file", "-p", "--diff3",
                 "-L", "this repo", "-L", "stamped-from template",
                 "-L", "current template", *paths],
                capture_output=True)
        except OSError as e:
            raise ValueError(f"cannot run git merge-file: {e}") from e
    # Exit status: 0 clean, 1..127 the number of conflicts, anything else an error.
    if not 0 <= result.returncode <= 127:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise ValueError(f"git merge-file failed: {detail}")
    return result.stdout.decode("utf-8"), result.returncode == 0


def _read(path: str) -> str:
    with open(path, encoding="utf-8") as f:
        return f.read()


def _read_exact(path: str) -> str:
    """Like _read, without newline translation: a merge must not turn a file's
    line endings into a whole-file change."""
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("init-claude", help="stamp CLAUDE.md (three cases)")
    p.add_argument("--template", required=True)
    p.add_argument("--project-name", required=True)
    p.add_argument("--version", required=True)
    p.add_argument("--existing", help="path to an existing CLAUDE.md (omit for the fresh case)")
    p.add_argument("--project-content", help="starter skeleton for the fresh case")

    p = sub.add_parser("update-splice", help="refresh the marker-fenced block")
    p.add_argument("--template", required=True)
    p.add_argument("--target", required=True)
    p.add_argument("--version", required=True)

    p = sub.add_parser("merge-settings", help="merge settings.json wiring")
    p.add_argument("--template", required=True)
    p.add_argument("--target", required=True)

    p = sub.add_parser("merge-workflow",
                       help="three-way merge a template change into a workflow "
                            "file; exits 1 with conflict markers on a conflict")
    p.add_argument("--base", required=True,
                   help="the template the target was stamped from")
    p.add_argument("--target", required=True, help="the repo's workflow file")
    p.add_argument("--template", required=True, help="the current template")

    args = ap.parse_args()

    try:
        if args.cmd == "init-claude":
            existing = _read(args.existing) if args.existing else None
            content = _read(args.project_content) if args.project_content else ""
            out = init_claude(_read(args.template), args.project_name,
                              args.version, existing, content)
            sys.stdout.write(out)
        elif args.cmd == "update-splice":
            out = update_splice(_read(args.target), _read(args.template), args.version)
            sys.stdout.write(out)
        elif args.cmd == "merge-settings":
            target = json.loads(_read(args.target))
            template = json.loads(_read(args.template))
            merged = merge_settings(target, template)
            sys.stdout.write(json.dumps(merged, indent=2, ensure_ascii=False) + "\n")
        elif args.cmd == "merge-workflow":
            out, clean = merge_workflow(_read_exact(args.base),
                                        _read_exact(args.target),
                                        _read_exact(args.template))
            sys.stdout.buffer.write(out.encode("utf-8"))
            if not clean:
                print("factory_stamp: the repo's edits conflict with the template "
                      "change; resolve the markers by hand", file=sys.stderr)
                return 1
    except ValueError as e:
        print(f"factory_stamp: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
