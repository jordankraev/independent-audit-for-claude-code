VERDICT: PASS_WITH_NOTES
GOAL MET: yes — GOAL is only the title "Advanced Query Processing Architecture", no plan. The change makes both split paths interpolate targets (expr, step, legendFormat) with applyTemplateVariables before splitting, so calculateStep and shard detection see the interpolated values. I found nothing contradicting that.

BLOCKERS
(none)

FIX
1. [other] public/app/plugins/datasource/loki/querySplitting.ts:299 (together with shardQuerySplitting.ts:52 and shardQuerySplitting.ts:163) — Targets are now interpolated more than once on every request. applyTemplateVariables is not idempotent because addAdHocFilters (datasource.ts:1127, via addLabelToQuery in modifyQuery.ts:147) has no de-duplication. Non-shard split path: runSplitQuery (pass 1), then datasource.runQuery -> DataSourceWithBackend.query, which calls applyTemplateVariables again (DataSourceWithBackend.ts:185, pass 2). Before this change that path interpolated once. Shard path: runShardSplitQuery (1), runSplitQuery per shard group (2), backend query per chunk (3). Scenario: a dashboard with an ad hoc filter `k="v"` sends `{a="b", k="v", k="v"}` (or two `| k="v"` label filters after a parser) to Loki, and the query inspector and Loki logs show the duplicated filters. A filter value or variable value that contains `$name` (for example `$foo` in an ad hoc value) is run through templateSrv.replace again on the later pass. If a variable called `foo` exists, the value is substituted a second time and the query changes. The extra templateSrv and lezer-parse work is repeated per shard group. Fix: interpolate in one place only, either mark targets as already interpolated or have the split functions not interpolate when they are called from runShardSplitQuery. Another option is to drop one of the layers and let runQuery's backend call do it.

NITS
1. public/app/plugins/datasource/loki/shardQuerySplitting.test.ts:112 — `toHaveBeenCalledTimes(5)` (1 call from runShardSplitQuery plus 4 from runSplitQuery) locks the repeated interpolation from FIX 1 into the test. It will break on any change to the shard grouping and would fail if FIX 1 is fixed.
2. public/app/plugins/datasource/loki/querySplitting.test.ts:75 and shardQuerySplitting.test.ts:84 — The new "Interpolates queries before execution" tests only pass because the mock templateSrv `replace` also replaces `$__auto`. The real applyTemplateVariables strips `__auto`, `__interval`, `__range` and the like from scopedVars (datasource.ts:1112) so they are left for the backend. The tests show that applyTemplateVariables is called, not that `$__auto` is interpolated in production, and the name and expectation (`[5m]`) say otherwise.
3. public/app/plugins/datasource/loki/shardQuerySplitting.test.ts:56 and :173 — The applyTemplateVariables mock mutates and returns its input query, unlike the real one (datasource.ts:1134), which returns a copy. That hides any aliasing between request.targets and the interpolated queries.

FIXED: —
QUESTIONS: —
NOT COVERED: —
LIMITS: Free checks (typecheck, lint, tests) were not run, as the brief says. FIX 1's effect on the real expression text is from reading addLabelToQuery and addAdHocFilters, not from running them. Behaviour of real templateSrv.replace on a second pass was not exercised.
