# Independent Audit for Claude Code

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
