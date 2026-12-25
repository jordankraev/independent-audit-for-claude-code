#!/usr/bin/env python3
"""Build every shipped file of /audit from src/.

    python3 build.py          write dist/
    python3 build.py --check  fail if dist/ is out of date (used by `npm run build`)

Sources:  src/SKILL.template.md  the helpers listed in SCRIPTS  src/auditor.md  src/page.html
Outputs:  dist/SKILL.md                  the skill (installed by the installer)
          dist/audit-for-claude-code.sh  installer (global, or --project)
          dist/audit-skill.zip           the skill as one folder, for Customize > Skills on claude.ai
          dist/audit-for-claude-code.html  the page, with the installer and zip embedded
          plugins/independent-audit/     the Claude Code plugin (listed in .claude-plugin/marketplace.json)
A maintainer's own variant is added when personal.json exists (it is not part of the public repo).
"""
import json
import base64
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent
SRC, DIST = ROOT / "src", ROOT / "dist"
EOF_MARK = "__AUDIT_EOF__"
VERSION = "1.9"
# Helper scripts shipped with the skill, in install order.
SCRIPTS = ["collect.sh", "checkpoint.sh", "findings.sh", "rules.sh", "guard.sh", "ui.mjs", "undo.sh", "auto.sh",
           "stophook.sh", "settings.mjs", "ci.sh", "audit-workflow.yml", "setup.sh",
           # Parts of the skill read only when they are needed. The last one also marks a current install (NEWEST).
           "ci-mode.md", "setup-mode.md"]
# Shown when typing /audit; the rest are in /audit menu.
HINT = 'argument-hint: "[menu | quick | deep | full | ui | auto | setup | report]"\n'
UPDATED = "25 December 2026"
# Files this tool installed (any version), so re-installing doesn't back them up.
OURS_RE = r"audit-for-claude-code|You are an independent auditor|audit/(collect|checkpoint)\.sh"


def read(name):
    return (SRC / name).read_text(encoding="utf-8")


PERSONAL_FILE = ROOT / "personal.json"
PERSONAL = json.loads(PERSONAL_FILE.read_text(encoding="utf-8")) if PERSONAL_FILE.exists() else None
PLUGIN = "independent-audit"
PLUGIN_DIR = ROOT / "plugins" / PLUGIN


def render_skill(personal):
    t = read("SKILL.template.md")
    if personal:
        v = dict(PERSONAL["skill"], HINT=HINT, MARK="", NEWEST=SCRIPTS[-1])
    else:
        v = {
            "USER": "the user", "USER_POSS": "the user's", "NEWEST": SCRIPTS[-1],
            "HINT": HINT,
            "MARK": "<!-- part of /audit for Claude Code (audit-for-claude-code) -->\n",
            "MISSING": "tell the user in one line to install the helpers: upload audit-skill.zip in Customize > Skills on claude.ai (it carries them, for every project and session), or on their computer run `bash audit-for-claude-code.txt` (the file from the install page).",
            "STRONG": " In those cases also tell the user in one line that this step deserves their strongest model.",
            "STRONG_FULL": " For a large or important build, also suggest switching to their strongest model first.",
        }
    for k, val in v.items():
        t = t.replace("{{%s}}" % k, val)
    if "{{" in t:
        raise SystemExit("unfilled placeholder in SKILL.template.md: " + t[t.index("{{"):][:30])
    return t


def heredoc(dest_var, content):
    if EOF_MARK in content:
        raise SystemExit("heredoc delimiter found inside content for " + dest_var)
    return f"cat > \"$TMPD/{dest_var}\" <<'{EOF_MARK}'\n{content}{EOF_MARK}\n"


INSTALL_LIB = r'''
TMPD="$(mktemp -d 2>/dev/null || mktemp -d -t audit-install)"
trap 'rm -rf "$TMPD"' EXIT

# Copy a file into place. If it would replace a file this tool didn't install
# (e.g. your own "auditor" agent), keep that one as <file>.bak first.
put() {
  src="$TMPD/$1"; dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [ -f "$dest" ] && ! cmp -s "$src" "$dest" && ! grep -qE 'OURS_RE' "$dest"; then
    cp "$dest" "$dest.bak"
    echo "Kept your existing $dest as $dest.bak"
  fi
  cp "$src" "$dest"
}
'''.replace("OURS_RE", OURS_RE)


def shared_installer():
    files = (
        heredoc("SKILL.md", render_skill(False))
        + "".join(heredoc(n, read(n)) for n in SCRIPTS)
        + heredoc("auditor.md", read("auditor.md"))
    )
    return r'''#!/usr/bin/env bash
# /audit for Claude Code (audit-for-claude-code) - an independent audit after each build step.
# Version ''' + VERSION + r'''.
#
#   bash audit-for-claude-code.txt            install for every project on this computer
#                                             (Claude Code desktop app or terminal)
#   bash audit-for-claude-code.txt --project  install into the current git project and commit
#                                             just those files; push, and Claude Code in the
#                                             browser (claude.ai/code) has /audit too
#
# macOS or Linux (on Windows use WSL or Git Bash). Re-running updates the files. A file it
# would replace that it didn't install is kept as .bak first.
# Remove: rm -rf ~/.claude/skills/audit ~/.claude/agents/auditor.md
#     or, in a project, from its top folder: git rm -r .claude/skills/audit .claude/agents/auditor.md (then commit)
set -e
command -v git >/dev/null 2>&1 || { echo "git is required - install it first."; exit 1; }

case "${1:-}" in
  "") MODE=global ;;
  --project) MODE=project ;;
  *) echo "usage: bash audit-for-claude-code.txt [--project]"; exit 1 ;;
esac
if [ "$MODE" = project ]; then
  ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Run this from inside your project folder (a git repo)."; exit 1; }
  DEST="$ROOT/.claude"
else
  DEST="$HOME/.claude"
fi
''' + INSTALL_LIB + "\n" + files + r'''
put SKILL.md      "$DEST/skills/audit/SKILL.md"
''' + "".join('put %s "$DEST/skills/audit/scripts/%s"\n' % (n, n) for n in SCRIPTS) + r'''put auditor.md    "$DEST/agents/auditor.md"
chmod +x "$DEST/skills/audit/scripts/"*.sh

if [ "$MODE" = project ]; then
  cd "$ROOT"
  set -- .claude/skills/audit .claude/agents/auditor.md
  git add -f -- "$@"
  echo "Installed /audit into this project ($DEST)."
  if git diff --cached --quiet -- "$@"; then
    echo "Already committed - nothing new."
  elif git commit -q -m "Add /audit (audit-for-claude-code)" --only -- "$@"; then
    echo "Committed the /audit files (nothing else). Push to use it in browser sessions: git push"
  elif [ -f "$(git rev-parse --git-path MERGE_HEAD)" ] || [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]; then
    echo "The files are installed, but a merge or rebase is in progress, so they weren't committed."
    echo "Finish it first, then run this installer again to commit them."
  else
    echo "Couldn't commit automatically. Run:"
    echo "  git -C \"$ROOT\" commit -m \"Add /audit\" -- .claude/skills/audit .claude/agents/auditor.md && git push"
  fi
  if git check-ignore -q .claude/audit-log.md 2>/dev/null || git check-ignore -q .claude/audit-findings.md 2>/dev/null; then
    echo "Note: .claude/audit-log.md and audit-findings.md would be gitignored. They're how browser sessions know"
    echo "      where the last audit ended and what's still open. If .gitignore has '.claude/', change it to"
    echo "      '.claude/*' and add the line '!.claude/audit-*.md'."
  fi
else
  echo "Installed /audit for all projects. Restart Claude Code, then type /audit after a build step."
fi
echo "How to use it: type /audit after each build step and it picks the right audit. /audit menu shows the options."
echo "Want it hands-free? Type /audit auto in a project, and Claude audits by itself after each step."
'''


def personal_installer():
    who = PERSONAL["name"]
    files = (
        "".join(heredoc(n, read(n)) for n in SCRIPTS)
        + heredoc("auditor.md", read("auditor.md"))
    )
    return r'''#!/usr/bin/env bash
# Installs or updates the /audit helpers for ''' + who + r''''s own Claude Code:
#   ~/.claude/audit/*.sh (the helper scripts) and ~/.claude/agents/auditor.md
# The skill text itself is the saved "audit" skill in the Claude account, not this file.
set -e
''' + INSTALL_LIB + "\n" + files + r'''
''' + "".join('put %s "$HOME/.claude/audit/%s"\n' % (n, n) for n in SCRIPTS) + r'''put auditor.md    "$HOME/.claude/agents/auditor.md"
chmod +x "$HOME/.claude/audit/"*.sh
echo "Installed/updated the /audit helpers. Restart Claude Code, then type /audit after each step (or /audit auto once per project)."
'''


ZIP_DESC = {
    True: (PERSONAL or {}).get("zip_desc", ""),
    False: "Independent audit after each build step: free checks first, then a fresh auditor reviews only what changed. Use when the user types /audit or says a build step is finished.",
}


def skill_zip(personal):
    """The skill as one folder for Customize > Skills on claude.ai: SKILL.md, the
    helper scripts and the auditor's instructions travel together, so it works in
    every project and session (desktop, browser, phone) with nothing else to install."""
    import io, zipfile
    md = render_skill(personal)
    lines = md.split("\n")
    for i, l in enumerate(lines):
        if l.startswith("description: "):
            lines[i] = "description: " + json.dumps(ZIP_DESC[personal])
            break
    if len(ZIP_DESC[personal]) > 200:
        raise SystemExit("claude.ai limits skill descriptions to 200 characters")
    files = [("audit/SKILL.md", "\n".join(lines))] + [("audit/scripts/" + n, read(n)) for n in SCRIPTS] \
        + [("audit/auditor.md", read("auditor.md"))]
    buf = io.BytesIO()
    # Stored, not compressed: deflate output can differ between zlib versions, and the
    # zip (and the page that embeds it) must build byte for byte the same on every machine.
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        for name, content in files:
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.external_attr = (0o755 if name.endswith(".sh") else 0o644) << 16
            info.compress_type = zipfile.ZIP_STORED
            z.writestr(info, content.encode("utf-8"))
    return buf.getvalue()


def page(installer):
    t = read("page.html")
    if t.count("__B64__") != 1:
        raise SystemExit("page.html must contain __B64__ exactly once")
    t = t.replace("__VERSION__", VERSION).replace("__UPDATED__", UPDATED)
    if t.count("__ZIP_B64__") != 1:
        raise SystemExit("page.html must contain __ZIP_B64__ exactly once")
    t = t.replace("__ZIP_B64__", base64.b64encode(skill_zip(False)).decode())
    return t.replace("__B64__", base64.b64encode(installer.encode()).decode())


PLUGIN_JSON = {
    "name": PLUGIN,
    "displayName": "Independent Audit for Claude Code",
    "description": "An independent audit after each build step: your own checks run first (free), then a fresh auditor that never saw the build chat reviews only what changed, double-checks its findings, and verifies the fixes.",
    "author": {"name": "Jordan Kraev", "url": "https://jordankraev.com"},
    "homepage": "https://jordankraev.com/audit",
    "repository": "https://github.com/jordankraev/independent-audit-for-claude-code",
    "license": "MIT",
    "keywords": ["audit", "code-review", "review", "quality", "security", "testing", "independent-review"],
}


PLUGIN_README = """# Independent Audit for Claude Code

An independent audit after each build step. Type `/independent-audit:audit` (or say "audit this step"):
your project's own typecheck, lint, tests and build run first, which costs nothing, then a fresh auditor
that never saw the build chat reviews only what changed since the last audit. Blockers, and fixes on risky
steps, are double-checked by a second auditor. It remembers its findings, fixes them in small checked stages
when you say so, and can undo a stage that made things worse.

Install, in Claude Code:

```
/plugin marketplace add jordankraev/independent-audit-for-claude-code
/plugin install independent-audit@jordankraev
```

Full documentation, benchmark and source: https://github.com/jordankraev/independent-audit-for-claude-code
Made by Jordan Kraev, https://jordankraev.com. MIT licence.
"""


def plugin_files():
    """The plugin: the skill (with its helpers and the auditor's instructions next to
    it, so the skill finds them in its own folder) and the auditor as a plugin agent."""
    pj = dict(PLUGIN_JSON, version=VERSION + ".0", icon="./.claude-plugin/icon.png")
    files = {
        ".claude-plugin/plugin.json": json.dumps(pj, indent=2) + "\n",
        "skills/audit/SKILL.md": render_skill(False),
        "skills/audit/auditor.md": read("auditor.md"),
        "agents/auditor.md": read("auditor.md"),
        ".claude-plugin/icon.png": (ROOT / "assets" / "icon-512.png").read_bytes(),
        "README.md": PLUGIN_README,
    }
    for n in SCRIPTS:
        files["skills/audit/scripts/" + n] = read(n)
    return files


def outputs():
    shared = shared_installer()
    out = {
        "SKILL.md": render_skill(False),
        "audit-for-claude-code.sh": shared,
        "audit-for-claude-code.html": page(shared),
        "audit-skill.zip": skill_zip(False),
    }
    if PERSONAL:
        out.update({
            "SKILL.personal.md": render_skill(True),
            "install-audit.sh": personal_installer(),
            "audit-skill-personal.zip": skill_zip(True),
        })
    return out


def all_outputs():
    files = {DIST / n: c for n, c in outputs().items()}
    files.update({PLUGIN_DIR / n: c for n, c in plugin_files().items()})
    return files


def main():
    check = "--check" in sys.argv[1:]
    stale = []
    for path, content in all_outputs().items():
        name = str(path.relative_to(ROOT))
        if check:
            old = path.read_bytes() if path.exists() else None
            if old != (content if isinstance(content, bytes) else content.encode("utf-8")):
                stale.append(name)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                path.write_bytes(content)
            else:
                path.write_text(content, encoding="utf-8")
            if name.endswith(".sh"):
                path.chmod(0o755)
    if check:
        if stale:
            print("build output is out of date - run: python3 build.py\n  " + "\n  ".join(stale))
            sys.exit(1)
        print("dist/ and plugins/ are up to date")
    else:
        print("built dist/ (" + ", ".join(outputs()) + ") and plugins/" + PLUGIN + "/")


if __name__ == "__main__":
    main()
