# SupremeOS Driver Engineering — Decision Log

> **Authority:** governance record under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) §0.1 and §0.4. This file is the
> **only** authoritative record of a driver-engineering decision's status. Any other document cites a
> decision by its DEC ID and does not restate whether it is approved.
>
> **At the time of writing no decision in this log is Accepted.** (This log was itself proposed by owner
> direction: DEC-002.)

---

## 1. Statuses

| Status | Meaning |
|---|---|
| **Proposed** | Written down for decision. Not in force. Nothing may be described as approved, adopted or accepted on its strength. |
| **Accepted** | The owner approved it. Requires all three: **approver** (a named person), **date**, and a **traceable record** (a commit authored by the approver, an approving review on a pull request, or a signed document stored in the repository). |
| **Rejected** | The owner declined it. The entry stays, with the reason. |
| **Superseded** | Replaced by a later decision, named in the entry. |

**Basis** records where a Proposed decision came from:

- *Owner direction*: the owner gave this direction in a working-session instruction on the stated date.
  The instruction is not stored in the repository, so it is **not** an acceptance record.
- *Earlier-draft claim*: an earlier draft called this "approved"; no record was found (§4).
- *Drafted*: written by the framework author; no owner direction yet.

To accept a decision the owner, or someone acting on the owner's recorded instruction, changes its status
here to **Accepted** and fills in approver, date and record in the same change. An agent never makes
that change on its own initiative.

## 2. Summary

| ID | Decision | Status | Basis | Used by |
|---|---|---|---|---|
| DEC-001 | Adopt the Driver Engineering Framework | Proposed | Earlier-draft claim ("Adopted 2026-12-08") | Master header, §0.4 |
| DEC-002 | This file is the authoritative decision log | Proposed | Owner direction, 2026-12-08 | Master §0.1, §0.3, §0.4 |
| DEC-003 | Every untraceable adoption or approval claim becomes Proposed | Proposed (applied editorially in this revision) | Owner direction, 2026-12-08 | §4; master §10.2 |
| DEC-004 | State provenance and command acknowledgement remain separate concepts | Proposed | Owner direction, 2026-12-08 | State standard §2, §7; DRV-CMD-06 |
| DEC-005 | Command outcomes are `not_sent`, `rejected`, `indeterminate`, `confirmed` | Proposed | Owner direction, 2026-12-08 | DRV-CMD-01, State standard §7.2; ADR 0025 |
| DEC-006 | One availability owner (provider registry); `Device.status` derived; lifecycle, binding and connectivity separate | Proposed, until implementation and migration implications are reviewed | Owner direction, 2026-12-08 | Master §5.5; DRV-AVAIL-04/05; ADR 0026 |
| DEC-007 | Driver certification is tied to the signed Hub release; independent driver packages are a future product decision | Proposed | Owner direction, 2026-12-08 | Validation standard §7, §8.1; master §8 item 9 |
| DEC-008 | A protocol-neutral command and error contract is developed through an ADR | Proposed | Owner direction, 2026-12-08 | ADR 0025; DRV-DIAG-04 |
| DEC-009 | The signed release artifact is the trust anchor; Hub-boot keys never establish trust in production | Proposed | Earlier-draft claim ("approved decision 2"; ADR 0004 amendment items 1–2) | Validation standard §8.1; DRV-REL-01/02; RG-4 |
| DEC-010 | `official` is the only driver channel | Proposed | Earlier-draft claim ("approved decision 3"; ADR 0004 amendment item 4) | Validation standard §8.2; DRV-REL-03 |
| DEC-011 | Legacy provenance default migrates only in the order declare → conform → require → flip | Proposed | Earlier-draft claim ("approved decision 1") | State standard §5; DRV-STATE-08 |
| DEC-012 | Audit `services/protocols/src/core/` before integrating, refactoring or removing it | Proposed | Earlier-draft claim ("approved decision 4") | Master §6 item 6 |
| DEC-013 | No credential spans customer sites; the Casambi fleet account is a deviation | Proposed | Earlier-draft claim ("approved decision 6") | Security standard §2 item 3; DRV-SEC-02; DEV-013 |
| DEC-014 | Build a protocol-level KNX simulator | Proposed | Earlier-draft claim ("approved decision 8") | Validation standard §5; DRV-VAL-04 |
| DEC-015 | `unbind` becomes required in the type once every driver passes conformance | Proposed | Earlier-draft claim (unnumbered "approved decision"; Driver-SDK "Approved direction") | Master §4 item 5; DRV-RES-01 target |
| DEC-016 | Release-gate exemption policy | Proposed | Drafted (master §9.7) | Master §9.7 |
| DEC-017 | Default role sets for driver routes | Proposed | Drafted (Security standard §3) | Security standard §3; RG-3 |
| DEC-018 | Where release records are stored | Proposed | Drafted (Validation standard §8.3) | Validation standard §8.3 |
| DEC-019 | Availability latency bounds and performance targets | Proposed | Drafted; provisional numbers, no measurement | Master §5.4; Validation standard §2 layer 11 |

### 2.1 Approval needed (2026-12-09)

No decision is accepted. DEC-001 stays Proposed until the final framework review **and** the first
enforcement milestone ([ENFORCEMENT-MILESTONE-1-PROPOSAL.md](./ENFORCEMENT-MILESTONE-1-PROPOSAL.md)).
Each decision needs the approvals marked below before it can become Accepted.

| ID | Product | Architecture | Migration | Security | Note |
|---|---|---|---|---|---|
| DEC-001 | ✓ | ✓ | | | Gated on final review + enforcement milestone 1 |
| DEC-002 | | ✓ | | | Governance only |
| DEC-003 | | ✓ | | | Already applied editorially |
| DEC-004 | | ✓ | | | |
| DEC-005 | ✓ | ✓ | ✓ | | UI must present `indeterminate` honestly; client vocabulary migration |
| DEC-006 | ✓ | ✓ | ✓ | | Tiles show `unavailable` after restart; data migration of persisted lifecycle (ADR 0026) |
| DEC-007 | ✓ | ✓ | | | Independent driver packages are a product decision |
| DEC-008 | | ✓ | ✓ | | New error codes need client tolerance first (ADR 0025 §6) |
| DEC-009 | | ✓ | | ✓ | Removes boot-key trust in production |
| DEC-010 | ✓ | | ✓ | ✓ | Data check for persisted non-official channels |
| DEC-011 | | ✓ | ✓ | | Order of the provenance default flip |
| DEC-012 | | ✓ | | | |
| DEC-013 | ✓ | | ✓ | ✓ | Casambi credential model; vendor terms first |
| DEC-014 | | ✓ | | | Engineering investment |
| DEC-015 | | ✓ | ✓ | | Shared-contract change |
| DEC-016 | ✓ | | | ✓ | Who may sign release exemptions |
| DEC-017 | ✓ | | | ✓ | Role sets for diagnostic/raw routes |
| DEC-018 | | ✓ | | | Release-record location |
| DEC-019 | ✓ | ✓ | | | Needs measurement before targets bind |

ADR 0025 §7 (command policy: refuse unreachable devices, no generic queue) belongs to DEC-005/DEC-008
and needs product and architecture approval.

## 3. Decisions

### DEC-001 — Adopt the Driver Engineering Framework

- **Status:** Proposed. **Basis:** earlier-draft claim; no record (§4).
- **Decision as proposed:** the master standard, the four technical standards, the conformance
  specification and this governance set become the engineering standard for SupremeOS drivers.
- **Consequence of acceptance:** precedence (master §0.2) takes effect; Accepted ADRs that conflict
  (master §10.4) must be amended; "class 4" review becomes a real control.

### DEC-002 — Authoritative decision log

- **Status:** Proposed. **Basis:** owner direction, 2026-12-08 ("Keep `DECISIONS.md` as a separate
  authoritative decision log").
- **Decision as proposed:** decisions and their statuses live only here (§1).

### DEC-003 — Untraceable claims become Proposed

- **Status:** Proposed; applied editorially in this revision. **Basis:** owner direction, 2026-12-08.
- **Decision as proposed:** a document may describe something as approved, adopted or accepted only
  if this log records it as Accepted. Every earlier claim without a record is restated as Proposed and
  mapped to a DEC entry (§4).

### DEC-004 — Provenance and acknowledgement are separate

- **Status:** Proposed. **Basis:** owner direction, 2026-12-08.
- **Decision as proposed:** `provenance` describes where a **state value** came from. Command
  acknowledgement describes what a **transport or device said about a command**. A protocol ACK is never
  recorded as state, never sets provenance, and never confirms a command on its own (DRV-CMD-06).
- **Evidence:** today no outcome record exists and the route reports only `accepted: true`
  (`routes/devices.ts:88-89` at `dd71f64`).

### DEC-005 — Four command outcomes

- **Status:** Proposed. **Basis:** owner direction, 2026-12-08.
- **Decision as proposed:** every command ends in exactly one of `not_sent`, `rejected`,
  `indeterminate`, `confirmed`, with the semantics in the
  [State and Command standard §7.2](./Driver-State-and-Command-Standard.md#72-outcomes-drv-cmd-01-target).
  The earlier seven-value vocabulary is mapped there and withdrawn.

### DEC-006 — Availability ownership

- **Status:** Proposed. It stays Proposed until the implementation and migration implications in
  [ADR 0026](../architecture/adr/0026-device-availability-ownership.md) are reviewed (owner direction).
- **Decision as proposed:** the provider registry is the single owner and writer; `Device.status` is
  derived from three separately recorded dimensions, lifecycle, binding and connectivity (master §5.5).
- **Evidence @ `dd71f64`:** `Device.status` is written only at creation (`home-service.ts:582`,
  `commissioning/src/index.ts:246`) and read by the web, mobile and installer clients, scene runs
  (`scene-runs.ts:107`), `installer-context.ts:2855` and Google voice (`cloud/voice/src/google.ts:83`).
  The provider lifecycle is written only by `driver-binding-engine.ts:43-61` and read by command
  routing (`provider-router.ts:24,69`). ADR 0023 does not mention `Device.status`.
- **Open questions:** listed in ADR 0026 §Open questions.

### DEC-007 — Certification tied to the signed Hub release

- **Status:** Proposed. **Basis:** owner direction, 2026-12-08.
- **Decision as proposed:** driver code ships only inside the signed Hub release. A driver certification
  record names the driver key and version, the Hub release version and its artifact checksum, and the
  source commit; it is valid only for that release. Independent driver packages (delivery outside a Hub
  release) are a future product decision and would need their own ADR and security review.
- **Absorbs:** ADR 0004 amendment item 3 ("certification is a per-driver record, not a Store signature").
- **Consequence:** the Driver Manager's `update()`/`rollback()` cannot change driver code and must not
  change the displayed version (DRV-VER-04, DEV-020).

### DEC-008 — Command and error contract through an ADR

- **Status:** Proposed. **Basis:** owner direction, 2026-12-08. No code in this phase.
- **Decision as proposed:** draft [ADR 0025](../architecture/adr/0025-command-outcome-and-error-contract.md).

### DEC-009 — Release trust anchor

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 2"; ADR 0004 amendment
  "owner-approved" items 1–2). No record (§4).
- **Decision as proposed:** the signed release artifact (Ed25519 preferred, OpenPGP alternative, SHA-256
  verified at install) is the only trust anchor for driver code; keys generated at Hub boot never
  establish release or driver trust in production.
- **Evidence @ `dd71f64`:** installer refuses unsigned releases (`deploy-steps.sh:335-400`); the gateway
  trusts a boot-generated `"supreme-dev-store"` key (`installer-context.ts:451-458`; DEV-018).

### DEC-010 — Official channel only

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 3"; ADR 0004 amendment item 4).
- **Decision as proposed:** only `official` exists; `community`, `certified` and `beta` are removed from
  the enum and the web client (DEV-017).

### DEC-011 — Legacy provenance default migration order

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 1").
- **Decision as proposed:** State standard §5 — never flip the missing-provenance default first.

### DEC-012 — `core/` audit first

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 4").
- **Decision as proposed:** no integration, refactor or removal of `services/protocols/src/core/` until a
  dependency and production-relevance audit is done (master §6 item 6).

### DEC-013 — Per-site credentials

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 6").
- **Decision as proposed:** no credential grants access to more than one customer site. Before
  redesigning Casambi, verify the vendor's authorization model (Security standard §2 item 3).

### DEC-014 — KNX protocol-level simulator

- **Status:** Proposed. **Basis:** earlier-draft claim ("approved decision 8").
- **Decision as proposed:** build the simulator specified in the Validation standard §5.

### DEC-015 — `unbind` required after conformance

- **Status:** Proposed. **Basis:** earlier-draft claim (master §4 item 5 "approved decision";
  Driver-SDK.md "Approved direction").
- **Decision as proposed:** `unbind` becomes required in `INativeProtocolDriver` only after every driver
  class passes the RG-2 conformance tests.

### DEC-016 to DEC-019 — Open policy items

| ID | Question | Current draft position | Needed from the owner |
|---|---|---|---|
| DEC-016 | May a release ship while failing RG-1, RG-2 or RG-5? | Only with a written, time-boxed exemption; never for RG-3 or RG-4 (a)(b)(c) (master §9.7) | Accept, amend or reject the policy; name who may sign exemptions |
| DEC-017 | Which roles may use diagnostic, raw and driver-management routes? | Security standard §3 role sets | Confirm role sets |
| DEC-018 | Where do release records live? | GitHub release notes body until an in-repository location is chosen | Choose a location |
| DEC-019 | Availability detection bounds (≤ 60 s persistent, ≤ 3 failed polls) and performance targets (p95 ≤ 100 ms) | Provisional, unmeasured | Accept as provisional targets, or commission a measurement first |

## 4. Traceability of earlier approval claims

**Search performed (2026-12-08):** every Markdown file on branch `docs/driver-engineering-standards`
(including `docs/HANDOFF_FULL_CHAT.md`), and the commit messages of all 956 commits reachable on
`origin` across all 35 remote branches. Terms: "approved decision", "owner-approved", "Approved
direction", "decision log", "driver engineering", "master standard". **No approval record was found.**

| Claim in the earlier draft | Location (earlier draft) | Now |
|---|---|---|
| "Status: Adopted 2026-12-08" | Master header | DEC-001, Proposed |
| "approved decision 1" | State standard §5 heading | DEC-011, Proposed |
| "approved decision 2" | Validation standard §8.1 heading | DEC-009, Proposed |
| "approved decision 3" | Validation standard §8.2 heading | DEC-010, Proposed |
| "approved decision 4" | Master §6 item 6 | DEC-012, Proposed |
| "approved decision 6" | Security standard §2 item 3 | DEC-013, Proposed |
| "Approved decision 8" | Validation standard §5 | DEC-014, Proposed |
| "approved decision" (unnumbered, `unbind` required) | Master §4 item 5 | DEC-015, Proposed |
| "Approved direction" (`unbind` required) | `docs/architecture/Driver-SDK.md` | DEC-015, Proposed |
| "Decision (owner-approved, 2026-12-08)", items 1–4 | ADR 0004 amendment | Items 1–2: DEC-009; item 3: DEC-007; item 4: DEC-010. All Proposed |
| "Implemented as policy" (four register entries) | Master §3 | "Policy only", class 5 (master §2.1) |
| Existing protocol-specific interface members "grandfathered" | Master DRV-ARCH-02 | Not migrated, no exemption recorded (DEV-023) |

**Numbering gap:** the earlier draft cites decisions 1, 2, 3, 4, 6 and 8. Decisions 5 and 7 are cited
nowhere. A numbered list probably existed outside the repository (for example in a working session);
its content for 5 and 7 is unknown. Nothing is inferred for them.
