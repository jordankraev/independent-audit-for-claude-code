VERDICT: PASS_WITH_NOTES
GOAL MET: yes — ROLLING_UPDATES preview feature added, both update-compatibility subcommands are gated on it, and docs, test image and tests are updated to enable it.

BLOCKERS

FIX
1. [other] quarkus/runtime/src/main/java/org/keycloak/quarkus/runtime/compatibility/CompatibilityResult.java:31-35 — RECREATE_UPGRADE_EXIT_CODE changes from 4 to 3, and 4 is reused for FEATURE_DISABLED. Scenario: a pipeline written against the previous behaviour treats exit 4 as "recreate required". After this change, exit 4 on a server without the feature means "feature disabled", and the real recreate result is 3. A script that only tests for 4 would then read a disabled feature as a recreate, and would miss a real recreate. The docs table (update-compatibility.adoc:~124-134) already listed 3 for recreate, so the change matches the docs. It is still an incompatible change to a published exit code and nothing in the change flags it. Fix: say so in the release notes or upgrade guide, or keep 4 for recreate and use a new code for FEATURE_DISABLED.

NITS
1. docs/guides/operator/advanced-configuration.adoc:446-450 — The CAUTION says that without the `rolling-updates` feature "the Operator will fail". In this snapshot nothing in operator/src/main references the feature or calls update-compatibility. UpgradeLogicFactory.create only handles RECREATE or an empty strategy. The sentence describes behaviour the code does not have. Reword it, or add the check.
2. operator/src/test/java/org/keycloak/operator/testsuite/integration/UpgradeTest.java:103-115 — createInitialDeployment returns early when updateStrategy == null, so the CR for the null-strategy runs does not enable `rolling-updates`. The feature is only enabled when a strategy is set. This works today because the operator does not read the feature, and the custom image is built with `--features=rolling-updates` (Dockerfile-custom-image). The two parameterized cases still run with different feature configuration. If the operator later enforces the flag, the null case breaks.
3. operator/scripts/Dockerfile-custom-image:5 and UpgradeTest.java:115 — The feature is enabled both at build time (image) and in the CR (`--features` at start). Features is a build-time option, so a start command that is not optimized and lists a different set of features triggers a re-augmentation at pod start. This is not wrong, but it adds start-up cost in the tests. Confirm that enabling it in both places is intended.
4. quarkus/tests/integration/src/test/java/org/keycloak/it/cli/dist/UpdateCommandDistTest.java:46-50 — testFeatureNotEnabled checks only the error text and cannot check the new exit code 4, because picocli.exit is a no-op in test launch mode (Picocli.java:203-207). FEATURE_DISABLED is therefore never asserted by any test.

FIXED: —
QUESTIONS: Is the 4 to 3 exit-code swap meant to be user-visible, or should RECREATE stay at 4?
NOT COVERED: —
LIMITS: Typecheck, lint, tests and build were not run, per the brief. I could not run the CLI to confirm that `--features=rolling-updates` is accepted by `update-compatibility` subcommands in the dist tests. I did confirm that the commands set includeRuntime() true and that Profile.isFeatureEnabled is the standard check.
