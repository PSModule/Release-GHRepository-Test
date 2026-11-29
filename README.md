# Release-GHRepository-Test

This private repository tests [Release-GHRepository](https://github.com/PSModule/Release-GHRepository) on GitHub Actions. It contains only synthetic data. Use it to verify a pinned action candidate before the producer publishes it. Test releases and tags belong to this repository only.

## Run a case

1. Use a short-lived GitHub App installation token scoped to `PSModule/Release-GHRepository-Test`. Use `Contents: write` for fixture branches and `Pull requests: write` for PRs, labels, and reading reports. Shelly already has these permissions. Do not store an app key or token in the fixture.
2. Open a same-repository PR to `main` that sets [`tests/Scenario.txt`](tests/Scenario.txt) to one case below. Include a unique synthetic change if the selected case is already on `main`. Apply only the labels listed for the case.
3. Use the `release-fixture-result` comment for the intended PR head and event. Its JSON has `source`, `head`, `run`, `attempt`, `scenario`, and `verified`. Wait for `verified: true` before continuing. Adding a label can start a new run; do not use the report from the unlabeled run to judge the labeled run.
4. For a push case, have an authorized reviewer follow the normal branch rules and squash-merge the PR. Use the `push` report on the same PR that names the exact squash commit. Do not merge `missing-decision`. Run one case at a time; the suite compares the whole test release and tag inventory before and after each run.

| Case | Release label | Expected result |
| --- | --- | --- |
| `preview` | `release:patch` | Plan and CI pass. Publish previews the tested commit after merge and creates no tag or release. |
| `staged` | `release:patch` | After merge, Publish consumes the same-run plan and creates one stable release and tag at the tested commit. |
| `one-step` | `release:patch` | After merge, Publish calculates on demand and writes the same version Plan previewed, at the exact tested commit. |
| `configured-default` | None | Plan uses the explicit `DefaultBump: patch`. After merge, the staged publisher creates the release and tag. |
| `missing-decision` | None | Calculate fails. CI still runs. Verify confirms that no version, release, or tag was created. |
| `skip` | `release:skip` | Plan returns `skip`. CI passes and Publish does not run. The release and tag inventory is unchanged. |
| `ci-failure` | `release:patch` | The PR can pass CI. After merge, CI fails deliberately on the pushed commit. Publish does not run and the inventory is unchanged. |
| `idle` | `release:skip` for a PR | The bootstrap case. It does not publish. |

Use the **Verify the fixture result** job or its PR report as the verdict. The overall run can fail for a deliberate negative case. Look for `No release bump` in Plan for the missing-decision case and for the intentional failure step for `ci-failure`. A missing report is not a pass. The app can read PR comments without new Actions permissions; people with Actions read access can follow the run link.

Keep test tags and releases as evidence. A subsequent write case must cover earlier merged changes that did not publish. Use the coverage marker and explicit bump from the action's [release range guidance](https://github.com/PSModule/Release-GHRepository/tree/3f22cf227aee5709f430eeb79885a2121807a629#usage). Use a new fixture commit instead of rerunning a push that already published.

## Maintain the suite

Only a maintainer updates the three action pins together in [`Release-Test.yml`](.github/workflows/Release-Test.yml). The app only needs to change synthetic fixture files. The suite uses repository-scoped Actions tokens for publication and reports; it does not mint or expose the orchestrator's credential.

Run the inventory assertion tests without GitHub credentials:

```powershell
Import-Module -Name Pester -RequiredVersion 6.1.0
Invoke-Pester -Path .\tests
```
