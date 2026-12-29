<!-- Contributors may open PRs from their forks. Only blurbery controls merges, updates to main and branches in blurbery/vivid. Follow CONTRIBUTING.md and AGENTS.md. Complete every section, including AI disclosure. The title becomes the commit subject on main, so write it as a Conventional Commit, for example "fix: keep focus on the last row". Once the PR is ready for review, PR checks fail until the title and every section are complete; on a draft, incomplete sections are warnings. -->

## Problem and reproduction

<!-- Describe the symptoms, expected behaviour, reproduction steps and root cause when known. Include enough detail for a reviewer to reproduce the issue. -->

## Implementation and impact

<!-- Explain what changed and why, relevant alternatives, affected providers/platforms, compatibility risks and failure/recovery behaviour. State what is deliberately unchanged. Update this section after follow-up changes. -->

## Validation

<!-- Give exact commands or CI links, tested revision, results and regression coverage. Separate passed, failed, skipped and not-run checks. Identify who performed any checks you did not run yourself. -->

## Performance

<!-- For performance claims, include measured before/after results, workload, environment and commands. Otherwise state why benchmarks are not applicable or that they were not run. Do not present estimates as measurements. -->

## Testing status

<!-- Ask whether this change has been tested only if the answer is not already known.
Physical devices, simulators and emulators are accepted. Missing, failed or
simulator-only testing does not require a draft PR or prevent review.
Report results honestly so blurbery can decide whether to merge. -->

- **Tested?** <!-- Yes / No / Partly; use existing confirmation rather than asking again. -->
- **Environment:** <!-- Physical device, simulator or emulator; model and OS if known. -->
- **Revision:** <!-- Tested commit or app version/build, if known. -->
- **Checks and results:** <!-- What was tested, by whom, and the observed outcome. -->
- **Limitations:** <!-- Failures, pending checks or behaviour not tested. -->

<!-- Documentation-only changes may say: Not applicable, documentation-only change.
Do not invent testing or claim another person’s checks as your own. -->

## Design impact and approval

> [!IMPORTANT]
> Only blurbery can approve design changes. Obtain prior, explicit approval and reference it here. Unapproved design changes must not be merged.

- **Design impact:** <!-- State “No design changes” or describe the approved visual/interaction changes. -->
- **Approval from blurbery:** <!-- Link/reference the approval, or “Not applicable, no design changes.” -->

## Documentation impact

<!-- Every PR must keep the docs up to date. List each thing this PR adds, alters or removes with the doc that covers it, or write “No documentation changes” and why; CONTRIBUTING.md (Covering a change in the docs) has the steps. Check the README and docs/ guides for the area you changed; THIRD_PARTY_NOTICES.md and the in-app licences when dependencies change; the privacy policy and in-app privacy text when what the app sends or stores changes; release docs when the release process changes. Separate documentation approval is not required. PR checks fail on links a PR breaks, paths it makes stale or mistypes, added em dashes, mapped changes without their doc, features without a guide and guides missing from docs/README.md; blurbery can add the docs-not-needed label when a mapped change or a feature needs none. -->

- [ ] I checked the docs this change affects and updated them in this PR, or explained above why none needed changes.

## AI disclosure

> [!IMPORTANT]
> Required for every PR. Incomplete disclosures are not ready for review or merge.

<!-- For blurbery’s own PRs, replace the fields with one accurate sentence,
for example: Implemented these changes with Astra as a tool.
Only name Astra when it was actually used. Other contributors follow the fields.
If AI was used, complete the fields below. If not, replace them with:
No AI assistance was used for this pull request.
Do not leave this section blank. Update it after further AI-assisted changes. -->

- **Tools / assistants used:**
- **Models used:** <!-- Give known labels, or explicitly state that the label is unavailable. -->
- **What AI helped with:** <!-- Code, tests, docs, review or other work. -->
- **My direction, review and validation:**
