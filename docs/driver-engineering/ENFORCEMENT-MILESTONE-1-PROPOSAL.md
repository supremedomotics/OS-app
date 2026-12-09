# Enforcement Milestone 1 — Requirement traceability validator (proposal)

> **Status: Proposed. Not implemented.** This is a technical proposal only. No script, CI job or
> workflow change exists for it. Implementation needs separate approval.
>
> Purpose: the first point at which the framework is enforced by CI rather than by review. DEC-001
> (framework adoption) stays Proposed until this milestone is delivered and the final framework review
> is complete ([DECISIONS.md §2.1](./DECISIONS.md#21-approval-needed-2026-12-09)).
>
> Implements: DRV-GOV-01 via CT-META-02
> ([Conformance specification §4.1](./Driver-Conformance-Test-Specification.md#41-framework-integrity)).

## 1. Scope

In scope: one validator over the framework documents, and one CI job that runs it.

Out of scope:

- Every per-driver and platform conformance test. They remain *specified, not executable*.
- Any change to driver, runtime or shared-contract code.
- Turning any requirement status to "Implemented".

## 2. Checks (all blocking)

| # | Check | Fails when |
|---|---|---|
| V1 | Unique IDs | A requirement, CT, MV, DEV or DEC ID is defined twice |
| V2 | Register shape | A register row does not have the nine columns of master §2.5, or M/C or Applies-to is empty |
| V3 | **Mandatory coverage** | A requirement marked `M` (or `C`) has neither ≥ 1 CT nor ≥ 1 MV whose entry carries an **approved** manual method (see §3) |
| V4 | Defined references | The register cites a CT/MV not defined in the specification, or any document cites an undefined DEV or DEC |
| V5 | Symmetric mapping | A CT/MV cites a requirement that does not list it back, or vice versa |
| V6 | No orphan tests | A CT/MV is defined but no requirement uses it |
| V7 | Not-met has a deviation | A requirement whose status contains "Not met" lists no DEV |
| V8 | IDs never removed | A requirement, CT, MV or DEV ID defined on the base branch is missing from the PR (IDs are never deleted or reused, master §0.3; a retired ID stays with status "Retired") |
| V9 | No false execution claims | A CT is described as passing, implemented or executable while no result file for it exists (initially: any such wording fails, since no CT is executable) |
| V10 | No silent acceptance | A DEC changes to `Accepted` without approver, date and record filled in the same change |

V1–V7 are the checks `verify_framework.py` already performs out of the repository (run on 2026-12-08
and 2026-12-09, all passing). V3, V8, V9 and V10 are new.

## 3. Approved manual verification

Today the MV table has no approval field. The milestone adds one column, **Method approved by / date**,
to Conformance specification §5. V3 accepts an MV only when this column is filled. At the start, all
nine MV entries are unapproved, so V3 would fail for the nine requirements they cover. The proposal
handles this explicitly rather than by weakening the check:

- The first enforcement PR records the nine MV methods for owner approval. CI turns green only once
  they are approved, or once each one is replaced by a CT.
- There is no allowlist that lets an unapproved MV pass.

## 4. Implementation design (for approval)

| Item | Proposal | Reason |
|---|---|---|
| Language | TypeScript, run with Node (`tools/driver-traceability/validate.mjs`), no new dependencies | The repository is a pnpm/Node monorepo; the `ts` CI job already has Node. Python would add a runtime dependency to that job |
| Parsing | Markdown table rows by ID prefix, with backtick-aware cell splitting (the same approach as the verified Python script) | The documents are the source of truth. A second, generated data file would drift |
| Inputs | `docs/driver-engineering/*.md` | Single location |
| Output | Human-readable list of failures with file and line; exit code 1 on any failure; optional `--json` for the release record later | |
| CI | New job `driver-traceability` in `.github/workflows/ci.yml`, triggered on `pull_request` and `push` to `main`, path-filtered to `docs/driver-engineering/**` and the validator itself | Cheap; runs only when relevant |
| Local | `pnpm run check:traceability` | Same command as CI |
| Tests | Fixture documents covering each of V1–V10 with one passing and one failing case | The validator must itself be tested before it gates anything |
| Required status | Mark the job required on `main` and `native-linux` branch protection | Otherwise it is advisory only |

## 5. Rollout

1. Approve this proposal (architecture).
2. PR 1: the validator, its fixture tests, and the CI job, **non-required**. It reports the current
   state: expected to fail V3 on the nine unapproved MVs.
3. Owner approves or replaces the nine MV methods.
4. PR 2: make the job required in branch protection.
5. Milestone complete: record the CI run URL and commit in master §10, and put DEC-001 to final review.

## 6. Risks

- **Markdown parsing is brittle.** Mitigation: fixture tests, and the validator fails closed when it
  cannot parse a row.
- **Required check on docs-only changes could block unrelated work.** Mitigation: path filter, so it
  runs only on framework documents.
- **V9 is a wording check, so it may produce false positives.** Mitigation: a fixed phrase list, with
  each match reported by line for review.
- **The milestone proves the documents are consistent, not that drivers conform.** Milestone 2 is the
  conformance harness (Conformance specification §2–§3, CT-META-01).
