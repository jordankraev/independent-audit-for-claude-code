# Independent Audit for Claude Code (/audit)

Edit only `src/`. Then run `python3 build.py` to regenerate `dist/` (the skill, the installer,
the skill zip and the page) and `plugins/independent-audit/` (the plugin), and `npm test` for the
regression tests. Never edit files in `dist/` or `plugins/` by hand. Scripts must stay compatible
with macOS bash 3.2 and BSD tools (`npm run lint` checks for bash 4 features).
