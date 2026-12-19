# Contributing

Issues and pull requests are welcome.

- Edit only `src/`. Run `python3 build.py` to regenerate `dist/` and `plugins/`, never edit those by hand.
- Run `npm test` and `npm run lint` before opening a pull request. Scripts must work with macOS's bash 3.2 and BSD tools.
- A bug fix comes with a regression test in `tests/run.sh`.
- Changes to what the auditor looks for or how it reports should say how they were checked; the benchmark in `benchmark/` shows how results were measured.
- Releases are cut by the maintainer: a merged `VERSION` bump in `build.py` publishes the GitHub release (see the README's Development section).
