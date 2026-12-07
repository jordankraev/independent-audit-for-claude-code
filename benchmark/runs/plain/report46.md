1. packages/features/apps/components/CredentialActionsDropdown.tsx:42-46 - The deleteCache mutation's onSuccess only calls the optional `onSuccess` prop (the wrapper's `props.onChanged`, which is often undefined). It never invalidates `viewer.calendars.connectedCalendars`. The disconnect mutation does invalidate it in onSettled. So after "Delete cached data" succeeds, the UI keeps showing the old "Last updated" timestamp and the delete action, as if the cache still existed, until something else refetches.

2. packages/app-store/googlecalendar/lib/CalendarService.ts:1024 (and packages/lib/server/repository/selectedCalendar.ts:400) - `updateManyByCredentialId(this.credential.id, {})` is meant to bump `SelectedCalendar.updatedAt`, but Prisma skips the write and does not apply `@updatedAt` when the update data is empty. The call is therefore a no-op that only costs an extra query on every cache refresh (including webhook-driven ones). Nothing reads `SelectedCalendar.updatedAt` anyway. The helper also takes `Prisma.SelectedCalendarUpdateInput`, which includes relation fields, where updateMany expects `SelectedCalendarUpdateManyMutationInput`.

3. packages/trpc/server/routers/viewer/calendars/connectedCalendars.handler.ts:27-35 - Cache status is looked up by `calendar.credentialId`. For delegation-credential calendars that id is the in-memory placeholder (-1), but their cache rows are stored under the real DB credential id, or are found by userId. So the cache status and the delete-cache action never appear for delegation users even when they have a cache. If an id did match, deleteCache (which looks up `credential.id = -1`) would fail.

4. packages/features/calendar-cache/calendar-cache.repository.ts:174-186 - `getCacheStatusByCredentialIds` takes `_max(updatedAt)` over all CalendarCache rows, including expired ones (`expiresAt < now`). Expired entries are never used, but the UI still reports a cache with a "Last updated" time and offers to delete it. The handler also creates `CalendarCacheRepository` directly, so this extra query runs even when the calendar-cache feature is disabled and the mock repository should be used.

5. packages/prisma/migrations/20250715160635_add_calendar_cache_updated_at/migration.sql:9 - `DEFAULT NOW()` backfills every existing cache row with the migration time. Until each row is rewritten, the new "Last updated" status shows the deploy time instead of when the data was really fetched. The leftover Prisma warning comment in the migration says the column has no default, which is wrong.

6. packages/trpc/server/routers/viewer/calendars/deleteCache.handler.ts:25 - When the credential is missing or belongs to someone else, the handler throws a plain `Error`. tRPC turns this into a 500 INTERNAL_SERVER_ERROR (logged as a server error) rather than a TRPCError NOT_FOUND/FORBIDDEN. The handler also skips the cache repository/feature-flag layer and does not check that the credential is a Google Calendar credential.

7. packages/features/apps/components/CredentialActionsDropdown.tsx:89 - The timestamp is formatted with a hard-coded `Intl.DateTimeFormat("en-US")`. It ignores the user's locale and 12/24h time-format setting, so every user sees a US-style date inside otherwise translated text.

8. packages/features/apps/components/CredentialActionsDropdown.tsx:84 - The "Cache Status" info block is wrapped in a focusable `DropdownMenuItem` that does nothing. Keyboard and screen-reader users land on a menu item with no action, and selecting it just closes the menu.

9. packages/features/apps/components/CredentialActionsDropdown.tsx:5 - The component imports `@calcom/platform-constants`, which is not a declared dependency of `@calcom/features`. It only resolves through workspace hoisting, and no other file in features imports it.

10. packages/lib/server/repository/user.ts:899-900 (and packages/lib/getConnectedDestinationCalendars.ts:21-28) - `updatedAt` and `googleChannelId` are added to the session-user selectedCalendars select and made required in `UserWithCalendars`, but nothing uses them. Every authenticated request now loads extra columns, and every other caller that builds a `UserWithCalendars` (API v1/v2) must now supply fields that are never read.

11. scripts/test-gcal-webhooks.sh:68 - `sed -i ''` is BSD/macOS-only syntax. With GNU sed on Linux, `''` is taken as the script and the real expression as a file name, so updating an existing GOOGLE_WEBHOOK_URL fails.

12. scripts/test-gcal-webhooks.sh:5 - `ENV_FILE="../.env"` is relative to the current working directory, not the script's location. Run from the repo root (`./scripts/test-gcal-webhooks.sh`), the script creates and edits a `.env` outside the repository.

13. scripts/test-gcal-webhooks.sh:30 - When a tmole process is already running, the URL is taken from /tmp/tmole.log, which may be stale, may come from another session, or may not exist if that tmole was not started by this script. The script can then write a dead tunnel URL to the env file.

14. scripts/test-gcal-webhooks.sh:17,49,58 - `cleanup` always does `exit 0`, so failures (rate limit hit, URL not found) exit with success status.

15. apps/web/package.json:11 - `dev:cron` changes from `ts-node` (a declared devDependency) to `npx tsx`. `tsx` is not a dependency, so `npx` downloads an unpinned package from the registry at run time, which is non-reproducible and a supply-chain risk. The change is also unrelated to this PR.
