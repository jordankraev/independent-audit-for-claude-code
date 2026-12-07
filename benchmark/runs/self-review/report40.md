1. pkg/services/cleanup/cleanup.go:77 - The cleanup ticker was changed from `time.Minute * 10` to `time.Minute * 1`. This has nothing to do with the batching change and looks like a leftover from testing. Every cleanup job (annotations, temp files, expired sessions, and so on) now runs 10x as often in production, which adds database load and lock contention.

2. pkg/services/annotations/annotationsimpl/xorm_store.go:534 - Debug logging at Error level is left in the production path. The call is `r.log.Error("Annotations to clean by time", ... "ids", ids, "cond", cond, "err", err)`. It runs on every batch, and on every cleanup run even when nothing is deleted. Each message dumps the full ID list (up to the batch size, 100 by default, or tens of thousands if configured) and the raw SQL condition. Normal operation floods the error log and can trigger error alerts. The "err" value logged here is always nil.

3. pkg/services/annotations/annotationsimpl/xorm_store.go:537 - Same problem. `r.log.Error("cleaned annotations by time", ...)` logs a successful result at Error level on every batch.

4. pkg/services/annotations/annotationsimpl/xorm_store.go:554 - Same problem for the max-count path. `r.log.Error("Annotations to clean by count", ... "ids", ids ...)` logs the full ID list at Error level.

5. pkg/services/annotations/annotationsimpl/xorm_store.go:557 - Same problem. `r.log.Error("cleaned annotations by count", ...)` logs a success at Error level.

6. pkg/services/annotations/annotationsimpl/xorm_store.go:576 - Same problem in CleanOrphanedAnnotationTags. `r.log.Error("Tags to clean", ... "ids", ids ...)` logs the full ID list at Error level.

7. pkg/services/annotations/annotationsimpl/xorm_store.go:579 - Same problem. `r.log.Error("cleaned tags", ...)` logs a success at Error level.

8. pkg/services/annotations/annotationsimpl/xorm_store.go:608 - The workaround for the parameter limit only covers SQLite. If the batch size is above 999 on SQLite, the IDs are inlined as literals. On every other database the IDs are always passed as bind parameters (`?,?,...`). Postgres and MySQL cap a statement at 65535 bind parameters. A configured `cleanupjob_batchsize` above 65535 makes `deleteByIDs` fail, and the cleanup returns an error on every run. The old single-statement sub-select had no such limit. The code should inline the IDs (they are int64, so this is safe) or split the delete into chunks for all dialects. The check also uses the configured batch size rather than `len(ids)`, so it inlines more often than needed.

9. pkg/services/annotations/annotationsimpl/xorm_store.go:663 - The `annotationTag` struct is added to non-test production code, but only the test file (`cleanup_test.go`) uses it. It also duplicates a locally scoped `annotationTag` type in `xorm_store_test.go:591`. It should live in a `_test.go` file. In production it is dead code.

10. pkg/services/annotations/annotationsimpl/cleanup_test.go:238 - The test helper now sets explicit `ID: int64(i + 1)` and uses `InsertMulti`. On Postgres, explicit IDs do not advance the sequence. A later insert in the same test DB that relies on auto-increment (for example a later subtest or test using the shared DB) can hit duplicate-key errors. The tests that cover the 40k-row case and the Postgres and MySQL paths (including the new large-batch code path) only run as integration tests, so they are skipped under `-short`. Nothing in the diff tests `deleteByIDs` on its own for a non-SQLite dialect.
