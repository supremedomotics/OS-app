# SupremeOS Driver Engineering — Master Standard

> **Status: Proposed — not adopted.** No adoption or approval of this standard is recorded. An earlier
> draft said "Adopted 2026-12-08"; no record supports that, so the claim is withdrawn
> ([DECISIONS.md](./DECISIONS.md) DEC-001, DEC-003). Until DEC-001 is Accepted, nothing in this
> framework is in force: requirements describe the target, and statuses describe the code at the
> baseline commit (§0.5).
> **Scope:** every official, first-party SupremeOS native protocol driver.
> **Authority (once adopted):** the single authoritative engineering standard for SupremeOS drivers. §0 defines precedence.
>
> This document defines requirements and records their **real** status. A requirement written here is
> not a claim that the requirement is met. §3 (Requirement Register) states for every requirement
> whether it is implemented, partially implemented, planned or unverified, and how (if at all) it is
> enforced today.

---

## 0. Authority, precedence and change control

### 0.1 Document set

The framework has five parts. Each fact is stated in exactly one of them.

| Part | Document | Role | Normative? |
|---|---|---|---|
| 1. Master standard | **This document** | Requirement register (IDs, mandatory/conditional, applicability, status, verification and deviation mapping), lifecycle/readiness/availability, discovery, multiple instances, health, diagnostics, configuration, versioning, production-blocking release gates | Yes (highest) |
| 2. Technical standards | [Driver-State-and-Command-Standard.md](./Driver-State-and-Command-Standard.md) | State provenance, feedback, freshness, command outcomes, execution and reliability | Yes |
| | [Driver-Security-Standard.md](./Driver-Security-Standard.md) | Credentials, authorization, isolation, parsing safety, supply chain, artifact trust | Yes |
| | [Driver-Protocol-Evidence-Standard.md](./Driver-Protocol-Evidence-Standard.md) | Evidence classes, evidence records, research rules | Yes |
| | [Driver-Validation-and-Certification-Standard.md](./Driver-Validation-and-Certification-Standard.md) | Test layers, validation levels, simulator requirements, certification records, release process | Yes |
| 3. Conformance specification | [Driver-Conformance-Test-Specification.md](./Driver-Conformance-Test-Specification.md) | CT and MV identifiers, fixtures, procedures, **measurable pass criteria**, applicable driver classes, evidence produced | Yes, for how each requirement is verified. It defines no requirement. |
| 4. Governance | [DECISIONS.md](./DECISIONS.md) | The only authoritative record of a decision's status | Governance record |
| | [DEVIATION-REGISTER.md](./DEVIATION-REGISTER.md) | Every known violation of a requirement at the baseline, with evidence and disposition | Governance record |
| | Release records (Validation standard §8.3) | Per-release gate results and exemptions | Governance record |
| 5. Implementation guidance | Guides: [Driver-SDK.md](../architecture/Driver-SDK.md), [Driver-Lifecycle.md](../architecture/Driver-Lifecycle.md), [Resource-Cleanup.md](../architecture/Resource-Cleanup.md), [Driver-Author-Guide.md](../architecture/Driver-Author-Guide.md), the AV SDK guides, protocol-specific guides | How to meet the requirements | Only where a register entry incorporates a named section **by reference** |
| | ADRs under [`../architecture/adr/`](../architecture/adr/) | Rationale (*why* a decision was made) | Rationale only |
| | [evidence/_TEMPLATE.md](./evidence/_TEMPLATE.md) and per-driver evidence records (`evidence/<driver>.md`), existing protocol research documents | Protocol facts and their evidence class | No: evidence, not requirements |
| | [`../drivers.md`](../drivers.md) | Fleet inventory (which drivers exist and what they are) | No: inventory |
| — | `SESSION_HANDOFF.md`, `TODO.md` | Current state and backlog | No |

### 0.2 Precedence

1. This master standard.
2. The four supporting standards. Each governs only its own subject; overlaps are resolved by the master.
   The conformance specification governs only how a requirement is verified; where its pass criteria
   and a requirement disagree, the requirement wins and the specification is corrected.
3. ADRs. They explain decisions. Where an ADR's text conflicts with a standard, the **standard wins**
   and the ADR must be amended in the same change that introduces or discovers the conflict.
4. Guides. A guide may explain and give examples. It **may not add, remove or relax a requirement**. A
   guide section becomes normative only when a register entry below incorporates it by reference.
5. Evidence records and protocol research. These record facts about a protocol or device. They never
   define generic requirements.
6. Handoff and TODO documents.

**While this standard is Proposed, these precedence rules are themselves proposed.** An Accepted ADR
remains in force as written even where it conflicts with this draft. Each such conflict is listed in
§10.4 and resolves only when the corresponding decision is Accepted.

### 0.3 Change control

- A requirement is added, changed or removed only by editing §3 of this document (or the owning
  supporting standard's own section that §3 points to) in the same change that justifies it.
- Changing a requirement's **status** or **enforcement class** requires citing the evidence: the test, CI
  job or code path that now enforces it. "Enforced" without a citable mechanism is not permitted.
- Any change to `INativeProtocolDriver`, `IBackendAdapter`, `BackendStateEvent` or `DriverManifest`
  requires an ADR with a migration plan covering every implementation **and** every test fake.
- A requirement ID is unique and is never reused. A withdrawn requirement keeps its row, marked
  **Withdrawn** with the reason.
- Every requirement maps to a CT or MV entry, and every Not met status maps to a DEV entry, in the same
  change (DRV-GOV-01).
- No document may describe a decision as approved, adopted or accepted unless [DECISIONS.md](./DECISIONS.md)
  records it as **Accepted** with approver, date and a traceable record. Other documents cite decisions
  by DEC ID only and do not restate their status.

### 0.4 Decisions

Decisions that shape this framework are recorded only in [DECISIONS.md](./DECISIONS.md). At the time of
writing **no decision is Accepted**. In particular: framework adoption (DEC-001), availability ownership
(DEC-006), certification tied to the signed Hub release (DEC-007), the command and error contract
(DEC-008, draft [ADR 0025](../architecture/adr/0025-command-outcome-and-error-contract.md)) and every
decision an earlier draft called "approved" (DEC-009 to DEC-015) are Proposed.

### 0.5 Evidence baseline

- **Baseline commit:** `native-linux` at `dd71f6462a6862d7aba98d197229542543882f69`
  (verified equal to `origin/native-linux` on 2026-12-08). This is the base commit of the
  documentation branch `docs/driver-engineering-standards`.
- Every "Current at baseline" status, every `file:line` citation without an explicit commit, and every
  deviation refers to this commit.
- **Out-of-baseline evidence** (an unmerged branch or uncommitted work) is cited with its commit or
  location, never changes a status, and is recorded only in the deviation register. Example: commit
  `6182a4c` on `origin/fix/modbus-state-integrity` changes the Modbus driver; it is not merged into the
  baseline and has not been reviewed under this framework (DEV-001).
- **Re-verification:** on 2026-12-08 the 42 `file:line` citations carried over from the earlier draft
  were checked mechanically against the baseline; all hold (§10.3).
- **Re-baselining:** when the documentation branch's base changes, every citation is re-checked, every
  affected status is updated with evidence, and this section names the new commit, all in the same
  change. A citation that was not re-checked is marked **Unverified**.

---

## 1. Scope

### 1.1 In scope

- Every class implementing `INativeProtocolDriver`
  ([`services/integration-layer/src/protocols/driver.ts`](../../services/integration-layer/src/protocols/driver.ts)).
  At the baseline (§0.5) there are **23** such classes in `services/protocols/src` (see
  [`../drivers.md`](../drivers.md) § Verified driver inventory).
- The SIL seams those drivers plug into: `SupremeNativeAdapter`, `SupremeIntegrationLayer`, and the
  Hub's state path in `services/gateway/src/context.ts`.
- Driver manifests, the Driver Manager and the release artifact that ships drivers to a Hub.

### 1.2 Out of scope (explicitly)

- **Third-party or external drivers.** SupremeOS has no external driver ecosystem: no loader, no
  sandbox, no publishing or upload path for integrators or third parties. None may be introduced
  under this standard. If an external ecosystem is ever proposed, it needs its own ADR and its own
  security standard first.
- Client UI behaviour, except where the client consumes driver state (provenance, availability).

### 1.3 First-party is not an exemption

Being written by Supreme Domotics confers no exemption from any requirement in this standard.

---

## 2. Vocabulary

### 2.1 Control status (used in every table)

| Status | Meaning |
|---|---|
| **Implemented** | The control exists in code and is exercised in production paths. Evidence is cited. |
| **Partially implemented** | It exists for some drivers or paths but not all. The gap is named. |
| **Planned** | Specified here; no implementation yet. |
| **Unverified** | It may exist, but it was not verified when this standard was written. It must be treated as absent until verified. |
| **Not implemented** | No control exists. Current behaviour is unconstrained. |
| **Not met** | Current code violates the requirement. The evidence cites the violation. |

Qualified forms: **Policy only** means the rule exists only in this documentation set. While this
standard is Proposed it is not in force, so it is class 5. (An earlier draft called this "Implemented as
policy"; that wording is withdrawn because a rule that appears only in documentation is not
implemented.) **Implemented by absence** means the prohibited capability does not exist in code.
**Implemented by construction** means the code's structure makes the violation impossible today, with no
check guarding that structure. None of these may be cited as an automated control.

A requirement is never marked Implemented because it appears in documentation. Implemented needs a
citable code path at the baseline.

### 2.2 Enforcement class

| Class | Meaning |
|---|---|
| **1 — Enforced automatically** | The type system, schema validation or a runtime check rejects a violation. |
| **2 — Verified by automated tests** | A test in CI fails on a violation. |
| **3 — Verified by physical testing** | Verified on real hardware, recorded in a physical validation record. |
| **4 — Reviewed manually** | A human checks it at review or release. Nothing automatic catches a regression. |
| **5 — Not enforced** | No mechanism exists yet. |

A requirement may list more than one class (for example "1 for the type, 2 for behaviour"). A class
is only claimed when the cited mechanism exists **now**.

**Class 4 while this standard is Proposed:** no review procedure under this standard is in force yet.
A "class 4" entry records the target review point; until DEC-001 is Accepted it gives no more
protection than class 5.

### 2.3 Validation levels

Defined normatively in [Driver-Validation-and-Certification-Standard.md §3](./Driver-Validation-and-Certification-Standard.md#3-validation-levels):
**L0** Unvalidated · **L1** Software-tested · **L2** Simulator-validated · **L3** Physically validated ·
**L4** Production-certified.

**At the baseline no driver holds L1 or higher**, because L1 requires the driver conformance suite
(planned, DRV-VAL-02). No driver is certified or hardware-validated.

### 2.4 Evidence classes

Defined normatively in [Driver-Protocol-Evidence-Standard.md §2](./Driver-Protocol-Evidence-Standard.md#2-evidence-classes):
`[DOC]` official documentation · `[VENDOR]` vendor-confirmed · `[PHYSICAL]` physically observed ·
`[REVERSE]` reverse-engineered · `[SIM/ASSUMED]` simulated or assumed.

### 2.5 Requirement attributes and applicability

Every register row (§3) carries these attributes:

| Column | Meaning |
|---|---|
| **ID** | `DRV-<FAMILY>-<nn>`. Unique, never reused (§0.3). |
| **Requirement** | The requirement, stated once. No other document restates it; they cite the ID. |
| **M/C** | **M** (mandatory): applies to every member of the applicability set, unconditionally. **C** (conditional): applies only when the stated condition holds for that driver; the driver's evidence record states whether it holds, with evidence. |
| **Applies to** | One or more applicability tags (below). |
| **Current at baseline** | Status (§2.1) and enforcement class (§2.2) at the baseline commit (§0.5), with the gap named. |
| **Evidence @ `dd71f64`** | Code, test or CI citations at the baseline commit. |
| **Target** | Enforcement class the requirement must reach. |
| **Verification** | CT and/or MV IDs in the conformance specification. **The measurable acceptance criteria are the pass criteria of those entries.** An MV entry states why automation is not yet possible. |
| **Deviation** | DEV IDs in the deviation register for known violations at the baseline, or "—". |

Applicability tags:

| Tag | Applies to |
|---|---|
| `ALL` | Every class implementing `INativeProtocolDriver` |
| `PLAT` | The Hub platform (SIL, gateway, Driver Manager, persistence, release pipeline), not an individual driver |
| `SHARED` | A driver class in which two or more devices share one link, session, host connection or client |
| `FEEDBACK` | A driver class with at least one capability that has a protocol feedback path |
| `NOFEEDBACK` | A driver class with at least one control that has no feedback path |
| `READ` | A driver class whose protocol can read current state on demand |
| `PERSIST` | A driver class using a persistent transport (TCP, tunnelling, WebSocket) |
| `POLL` | A driver class that learns state by polling |
| `DISC` | A driver class whose `discover()` can return devices |
| `MULTI` | A manifest key installed as more than one instance on one Hub |
| `CFG` | A driver with a manifest `configSchema` |
| `SECRET` | A driver with `secret` configuration fields or credential-bearing protocol traffic |
| `RAW` | A driver implementing a wire-level pass-through (Security standard §8) |
| `QUEUE` | A driver that holds commands while disconnected |
| `KNX` | A driver speaking KNXnet/IP |

Tag membership for each driver class is declared in its evidence record and in its conformance harness
registration (CT-META-01 checks that the declaration exists). Until those exist, membership is
**Unverified**, and no driver may be excused from a requirement because of a tag it has not declared
with evidence.

---

## 3. Requirement register

Every generic driver requirement is listed here exactly once, under an ID that is never reused.
"Authority" (in each heading) names the section that specifies the detail. The columns are defined in
§2.5: "Current at baseline" is the status and enforcement class at the baseline commit (§0.5), with
evidence; "Target" is the enforcement class the requirement must reach; "Verification" names the
conformance tests (CT) or manual verification entries (MV) in the
[conformance specification](./Driver-Conformance-Test-Specification.md) that hold its measurable
acceptance criteria; "Deviation" names entries in the [deviation register](./DEVIATION-REGISTER.md).

### 3.1 Architecture and SDK (authority: §4)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-ARCH-01 | Every native driver implements `INativeProtocolDriver`. It is the only code that knows its wire protocol; nothing above the SIL speaks protocol. | M | ALL | Implemented · class 1 (type), class 4 (no protocol leakage) | `driver.ts` | 1 + 4 | MV-01 | — |
| DRV-ARCH-02 | No new protocol-specific member may be added to the generic driver or adapter interfaces. Protocol-specific data travels through `getCapabilityConfig`, `getDiagnostics` or a capability. | M | PLAT | Partially implemented · class 4. Four existing protocol-specific members are not yet migrated (DEV-023; no recorded exemption): `getAvrInputs`, `setAvrInputCustomName`, `knxFeedbackDiagnostics`, `isSubscribedToGa` | `driver.ts:117,124,164,168` | 4, migration of existing members by ADR | CT-ARCH-02 | DEV-023 |
| DRV-ARCH-03 | Every driver class a Hub can run has a manifest in `FIRST_PARTY_MANIFESTS`. | M | ALL | Partially implemented · class 5. 17 manifests; 7 boot-gated driver classes have none: AirPlay, Ajax, Shelly, SIP, Sonos, Tuya, WiiM | `services/drivers/src/manifests.ts`, `services/gateway/src/bootstrap.ts:210-263` | 2 | CT-ARCH-01 | DEV-022 |
| DRV-ARCH-04 | One source of version truth: the manifest version equals the version a driver reports in diagnostics. | M | ALL | Partially implemented · class 5. Drift: `supreme-devialet` manifest `1.0.0` vs `DRIVER_VERSION = "11.0.0-fusion-d11"` | `devialet-driver.ts:58` | 2 | CT-VER-02 | DEV-021 |
| DRV-ARCH-05 | Interface or contract changes follow §0.3 (ADR plus migration plan covering implementations and test fakes). | M | PLAT | Policy only: a documented rule in this Proposed standard, not in force (§2.1) · class 5 | this document | 4 | MV-02 | — |

### 3.2 Resource ownership and cleanup (authority: §5.3; detail incorporated by reference from [Driver-SDK.md § Contract details for `unbind()`](../architecture/Driver-SDK.md#contract-details-for-unbind) and [Resource-Cleanup.md](../architecture/Resource-Cleanup.md))

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-RES-01 | `unbind(deviceId)` releases every per-device resource. It is idempotent, it is a no-op for an unknown device, and immediately afterwards `manages()` is false and `getState()` is null. | M | ALL | Partially implemented · class 2 for 8 of 23 drivers (AVR, HEOS, Yamaha, Devialet, MQTT, both KNX, Apple TV). Implemented, but without a dedicated `unbind` test, on the other 15. Optional in the type. | `*-driver.test.ts`; `driver-lifecycle-unbind.e2e.test.ts` | 1 (required in the type, after all drivers pass DRV-VAL-02; DEC-015, Proposed) + 2 | CT-RES-01, CT-RES-02 | — |
| DRV-RES-02 | A shared resource (link, topic, group address, client) is released only when the last binding that references it is removed. | M | SHARED | Partially implemented · class 2 for AVR, HEOS, KNX, MQTT, Yamaha | Resource-Cleanup.md audit table | 2 (conformance) | CT-RES-03 | — |
| DRV-RES-03 | `disconnect()` releases everything `bind()` acquired, for every remaining binding. | M | ALL | Partially implemented · class 4 | Resource-Cleanup.md | 2 | CT-RES-05 | — |
| DRV-RES-04 | Every subscription a driver makes can be individually unsubscribed. | M | ALL | Implemented for KNX and Matter after the cleanup effort; otherwise Unverified · class 4 | Resource-Cleanup.md | 2 | CT-RES-06 | — |
| DRV-RES-05 | A device can be unbound and rebound on the same driver instance. | M | ALL | Partially implemented · class 2 (native adapter; Yamaha) | `native-adapter.test.ts`, `yamaha-driver.test.ts` | 2 | CT-RES-04 | — |
| DRV-RES-06 | No timer, socket, listener or pending promise survives `unbind` or `disconnect` of the resources it served. | M | ALL | Unverified · class 5 | — | 2 (conformance with handle accounting) | CT-RES-05, CT-RES-07 | — |

### 3.3 Lifecycle, readiness and availability (authority: §5)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-LIFE-01 | Transport connectivity alone never makes a device operational. Readiness is the conjunction defined in §5.2. | M | ALL, PLAT | Planned · class 5. Readiness today is `isConnected()` per driver instance, plus `fullySynced` on five AV drivers | `adapter.ts` `DriverDiagnosticsSnapshot.fullySynced` | 2 | CT-LIFE-01 | — |
| DRV-LIFE-02 | One driver's connect failure never prevents other drivers from connecting. | M | PLAT | Implemented · class 4 (no dedicated test found) | `native-adapter.ts` `wireDriver` | 2 | CT-LIFE-02 | — |
| DRV-AVAIL-01 | Every device has an availability (`online` / `offline` / `unavailable`) that is owned and updated from driver liveness. | M | ALL, PLAT | **Not implemented** · class 5. `Device.status` is set to `online` at creation (`home-service.ts:582`, schema default `entities.ts:125`) and never updated. The ADR-0023 provider lifecycle (`device-lifecycle.ts`) is set to `ONLINE` by `DriverBindingEngine.bind()` as soon as `bind()` returns (`driver-binding-engine.ts:51`), and no production code ever writes `OFFLINE` | `TODO.md` "Device availability (`Device.status`) is owned by nobody" | 2 (+3 for L3) | CT-AVAIL-01, CT-AVAIL-06 | DEV-005, DEV-006 |
| DRV-AVAIL-02 | Availability detection meets the §5.4 latency bounds. Recovery to `online` requires an observed resynchronization. | M | PERSIST, POLL | Planned · class 5 | — | 2 (+3) | CT-AVAIL-01, CT-AVAIL-02 | — |
| DRV-AVAIL-03 | A gateway, bus or shared-link fault marks exactly the devices that depend on it unavailable, and no others. A single-device fault marks only that device. | M | SHARED | Planned · class 5 | — | 2 | CT-AVAIL-03 | — |
| DRV-LIFE-03 | Every driver-instance operation (install, configure, enable, disable, uninstall) returns success only when the running state matches the persisted state afterwards; otherwise it returns a failure that names the instance and the cause. | M | PLAT | **Not met** for install: when the runtime stack fails to start, `installDriver` logs the error and returns the persisted record (`status: "active"`) as success. The registry view reports `error` only afterwards, from the lifecycle stage · class 5 | `installer-context.ts:3112-3122`, `:1822` | 2 | CT-LIFE-03 | DEV-026 |
| DRV-LIFE-04 | Disabling a driver instance stops it and releases its resources (DRV-RES-03) without deleting its devices, bindings or configuration; while disabled its devices are `unavailable`; re-enabling restores them without re-commissioning. | M | PLAT | Partially implemented: disable persists `enabled: false` and re-registers the stack (stop); devices and bindings are kept. Device availability is not updated (DRV-AVAIL-01) · class 5 | `driver-manager.ts:324-334`; `installer-context.ts:3104-3109` | 2 | CT-LIFE-04 | DEV-005 |
| DRV-LIFE-05 | Uninstalling a driver instance removes every record it owns (devices, protocol bindings, provider records, configuration and secrets) and leaves no orphaned row; each scene, automation or keypad mapping that referenced a removed device is reported in the operation result. | M | PLAT | Partially implemented: devices and per-capability protocol bindings are removed; provider-record, pending-device and scene/automation reference handling are Unverified · class 5 | `installer-context.ts:3127-3165`; `driver-manager.ts:336-340` | 2 | CT-LIFE-05 | — |
| DRV-LIFE-06 | After a Hub restart every enabled, configured instance is re-registered and every persisted binding is re-bound before the instance reports `ready`; a binding that cannot be restored is reported per device, never dropped silently. | M | ALL, PLAT | Partially implemented: the lifecycle runs `restoring_bindings` and `rebinding_devices` stages; per-binding failure reporting is Unverified · class 5 | `installer-context.ts:282-293` | 2 | CT-LIFE-06 | — |
| DRV-AVAIL-04 | Each device's availability is derived from three separately recorded dimensions, lifecycle, binding and connectivity (§5.5), held by one authoritative owner. `Device.status` is a projection of those dimensions and has no other writer. | M | PLAT | **Not implemented** · class 5. The ADR-0023 `DeviceLifecycleState` mixes binding progress (`BINDING`, `BOUND`), liveness (`ONLINE`, `OFFLINE`) and administration (`REMOVED`) in one value; `Device.status` is a separate field written only at creation. Owner: DEC-006 (Proposed) | `device-lifecycle.ts:10-33`; `driver-binding-engine.ts:43-61`; `home-service.ts:582`; `commissioning/src/index.ts:246` | 2 | CT-AVAIL-04 | DEV-006 |
| DRV-AVAIL-05 | Every consumer of availability (UI, scenes, automations, voice, bridges) reads the derived value and treats `unavailable` as not online. | M | PLAT | **Not met**: Google voice reports `online: device.status !== "offline"`, so `unavailable` is reported online · class 5 | `cloud/voice/src/google.ts:83`; readers: `scene-runs.ts:107`, `installer-context.ts:2855`, `apps/web-homeowner/src/device-tile.tsx:123`, `apps/mobile/lib/widgets/climate_console.dart:351` | 2 | CT-AVAIL-05 | DEV-007 |

### 3.4 Health and fault isolation (authority: §6)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-HEALTH-01 | A critical condition (transport down, authentication failure, feedback absent beyond threshold) always determines the health verdict. No score or average may mask it. | M | PLAT | **Not met** by the only generic engine. `computeDriverHealth` returns `healthy` (score 94) for `connectionState: "disconnected"` with the other four states connected. The engine has no production consumer. Class 5 | `services/protocols/src/core/driver-health-engine.ts:56-89` | 2 | CT-HEALTH-01 | DEV-008 |
| DRV-HEALTH-02 | Per-device feedback freshness (time of last observed state) is available to diagnostics. | M | FEEDBACK | Partially implemented · `lastResponseAt` for the five drivers that use `DriverDiagnosticsTracker`; class 5 | `driver-diagnostics.ts` | 2 | CT-HEALTH-02 | — |
| DRV-ISO-01 | A hung or failing driver call (discover, command, getState, refresh) cannot block other drivers or the Hub's request handling. | M | PLAT | Partially implemented. Connect is isolated; discovery runs drivers sequentially with no per-driver timeout; `sil.command` has no timeout. Class 5 | `native-adapter.ts` `discoverWithStatus`; `sil.ts` `command` | 2 | CT-ISO-01, CT-DISC-05 | DEV-009 |
| DRV-ISO-02 | One device's failure does not degrade commands or state for other devices on the same driver or link beyond what the shared physical medium forces. | M | SHARED | Unverified · class 5 | — | 2 (+3) | CT-ISO-02, CT-AVAIL-03, CT-RES-03 | — |

### 3.5 State and command (authority: [Driver-State-and-Command-Standard.md](./Driver-State-and-Command-Standard.md))

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-STATE-01 | Every state event a driver emits declares `provenance`. | M | ALL | Partially implemented · class 2 for KNX only (2 of 23 classes) | `knx-driver.ts`, `knx/supreme-knx-driver.ts`, `knx-state-provenance.e2e.test.ts` | 1 (required field) + 2 | CT-STATE-01 | DEV-001, DEV-002, DEV-003 |
| DRV-STATE-02 | A value a driver only commanded, inferred or cannot vouch for is never emitted as `observed`. | M | ALL | Partially implemented. **Violated** by Modbus (`modbus-driver.ts:169`) and DALI (`dali-driver.ts:160-167`), which emit commanded values with no provenance, so they are treated as observed. Class 2 for KNX only. | State standard §3 | 2 | CT-STATE-02, CT-STATE-03 | DEV-001, DEV-002 |
| DRV-STATE-03 | Only `observed` state is persisted, feeds automations, voice, HomeKit, the Matter bridge, analytics and keypad feedback, confirms scene-run steps, or populates the native adapter's state cache. | M | PLAT | Implemented at the Hub gates · class 2. Its protection depends on DRV-STATE-01/02. | `context.ts:984,1134,1220`; `native-adapter.ts:99` | 2 | CT-STATE-07 | — |
| DRV-STATE-04 | An unknown value is never encoded as a definite one (for example `moving: false` without a protocol motion signal). | M | ALL | Partially implemented. KNX emits `moving: null`; hardcoded `moving: false` at 8 sites (State standard §4.3). Class 5 elsewhere. | State standard §4.3 | 2 | CT-STATE-04 | DEV-004 |
| DRV-STATE-05 | `observed` comes only from a declared status or feedback source. A command address or echo is never feedback unless explicitly declared so. | M | FEEDBACK | Implemented for KNX · class 2; Unverified for every other bus protocol | Phase 3.5 gate record | 2 | CT-STATE-02, CT-STATE-03 | — |
| DRV-STATE-06 | A control with no feedback declares it (`feedback: "none"`). Its command outcome is `indeterminate` (reason `no_feedback_declared`), never `confirmed`. | M | NOFEEDBACK | Implemented for KNX (Hub plus Dart client) · class 2; Planned elsewhere | Phase 3.5 gate record | 2 | CT-STATE-05, CT-CMD-03 | — |
| DRV-STATE-07 | After a reconnect a driver re-reads state where the protocol allows, before reporting the device ready. Stale cached values are never re-emitted as fresh observations. | C: the protocol can read current state | READ | Unverified · class 5 | — | 2 | CT-STATE-06, CT-AVAIL-02 | — |
| DRV-STATE-08 | The legacy default (missing provenance treated as `observed`) changes to `unknown` only after DRV-STATE-01 reaches class 1. | M | PLAT | Planned · class 5 | State standard §5 | 4 (sequenced change) | MV-03 | — |
| DRV-CMD-01 | Every command resolves to exactly one final outcome, `not_sent`, `rejected`, `indeterminate` or `confirmed`, with the semantics of State standard §7.2. Accepting a command, writing it, or receiving a protocol acknowledgement is never reported as `confirmed`. | M | ALL, PLAT | Partially implemented: Dart `CommandTracker` and Hub scene runs confirm only from observed state. `POST /v1/devices/:id/command` returns only `accepted: true`. Class 2 (client and scene runs). | `routes/devices.ts:88-89`; `scene-runs.ts` | 2 | CT-CMD-01, CT-CMD-02, CT-CMD-03, CT-CMD-04 | DEV-010 |
| DRV-CMD-02 | Every Hub command has an identifier and a deadline. | M | PLAT | Planned · class 5 | — | 2 | CT-CMD-06 | — |
| DRV-CMD-03 | Non-idempotent commands (toggle, relative step, momentary, start/stop movement) are never automatically retried or queued for replay. | M | ALL | Unverified per driver · class 5. Latent violation: KNX offline queue (State standard §7.4) | `knx/offline-command-queue.ts` | 2 | CT-CMD-07 | DEV-011, DEV-028 |
| DRV-CMD-04 | Any queued command expires no later than its capability's confirmation deadline. | M | QUEUE | **Not met (latent)**: KNX offline queue TTL defaults to 300 s against a 10 s `onoff` deadline. The queue is in the discovery-only driver. Class 5 | `offline-command-queue.ts:50`; `scene-runs.ts:34`; `installer-context.ts:845-850` | 2 | CT-CMD-08 | DEV-011 |
| DRV-CMD-05 | Commands are schema-validated before reaching a driver; a driver rejects a command it does not support with an error, never silently. | M | ALL, PLAT | Implemented · class 1 (zod `CommandRequest` at the route) + class 4 (driver rejection) | `routes/devices.ts:68` | 1 + 2 | CT-CMD-09 | — |
| DRV-CMD-06 | A protocol acknowledgement is recorded on the outcome as transport evidence (`ack`) and never, by itself, produces `confirmed`. Only an `observed` state event satisfying the command, arriving before its deadline, does. | M | ALL, PLAT | Partially implemented: the Dart `CommandTracker` and Hub scene runs confirm only from observed state. No outcome record exists, so no `ack` is recorded · class 2 (client and scene runs) | `scene-runs.ts`; State standard §6 | 2 | CT-CMD-03, CT-CMD-04 | DEV-010 |
| DRV-CMD-07 | When the Hub cannot establish whether a command reached the device (write timeout, connection lost after the write began, unknown delivery), the outcome is `indeterminate`, never `not_sent`. | M | ALL, PLAT | **Not implemented** · class 5. `command()` returns `Promise<void>`; a plain `Error` thrown by a driver becomes HTTP 500 `internal`, which cannot distinguish "not sent" from "may have been sent" | `driver.ts` `command`; `http-errors.ts:25-28` | 2 | CT-CMD-03, CT-CMD-01 | DEV-010 |
| DRV-CMD-08 | A final outcome never changes. A state observed after the deadline updates device state but does not turn an `indeterminate` outcome into `confirmed`. | M | PLAT | **Not implemented** (no outcome record) · class 5 | — | 2 | CT-CMD-05 | — |
| DRV-CMD-09 | After an `indeterminate` outcome the driver re-reads the affected state where the protocol supports a read; the result is reported as `observed` state, not as a retroactive confirmation. | C: the protocol can read current state | READ | **Not implemented** · class 5 | — | 2 | CT-CMD-10 | — |

### 3.6 Diagnostics and observability (authority: §7)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-DIAG-01 | Diagnostics report genuine values or `null`, never a placeholder. | M | ALL | Unverified: stated in the `DriverDiagnosticsSnapshot` doc comment; not checked per driver · class 5 | `adapter.ts` `DriverDiagnosticsSnapshot` doc | 4 | MV-04 | — |
| DRV-DIAG-02 | Every diagnostic buffer is bounded. | M | ALL, PLAT | Implemented for the trace ring (200), `PacketRecorder` (1000, unused) and the feedback hop map · class 4 | `driver-diagnostics.ts`; `core/packet-recorder.ts` | 2 | CT-DIAG-01 | — |
| DRV-DIAG-03 | No credential, token, key or password appears in logs, traces, diagnostic exports or support bundles. | M | ALL, PLAT | Partially implemented: API masking and encryption at rest exist; there is no redaction utility and no redaction test · class 5 for traces and exports | Security standard §5 | 2 | CT-SEC-05 | — |
| DRV-DIAG-04 | Driver failures reach clients as typed `SupremeError` categories with actionable messages, never raw exceptions. | M | ALL, PLAT | Partially implemented · class 4 (drivers throw plain `Error`; route and adapter layers map some) | `native-adapter.ts` `bind` | 2 | CT-DIAG-02 | DEV-010 |
| DRV-DIAG-05 | Production logs contain no per-event device-state payload tracing at info level. | M | PLAT | **Not met**: Matter bridge `console.log` "TRACE F->G" on every state event · class 5 | `context.ts:1221` | 2 (lint) | CT-DIAG-03 | DEV-012 |
| DRV-DIAG-06 | Command lifecycle traces correlate request, dispatch, response and outcome through one identifier. | M | PLAT | Partially implemented: AVR diagnostic `traceId` only; HTTP request ID exists separately · class 5 | `adapter.ts` `traceId`; `server.ts` `genReqId` | 2 | CT-CMD-06 | — |

### 3.7 Security (authority: [Driver-Security-Standard.md](./Driver-Security-Standard.md))

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-SEC-01 | Driver credentials are encrypted at rest and masked in every API response. | M | SECRET | Implemented · class 1 + 2 | `services/drivers/src/secret-store.ts` (+ test) | 1 + 2 | CT-SEC-01, CT-SEC-05 | — |
| DRV-SEC-02 | No credential is shared across customer sites. | M | SECRET | **Not met**: fleet-wide Casambi cloud account (DEV-013) · class 5 | `.github/workflows/casambi-credentials.yml` | 4 + 2 | MV-08 | DEV-013 |
| DRV-SEC-03 | Developer-only driver routes (raw command, trace, diagnostic export, KNX feedback diagnostics) are authorized **server-side** by role **and** by server-side Developer Mode. | M | PLAT | **Not met**: `control` / `view` permission only; Developer Mode is enforced only in the client · class 5 | `routes/devices.ts:239-345` | 2 | CT-SEC-02 | DEV-014 |
| DRV-SEC-04 | Wire-level escape hatches reject framing and control characters. | M | RAW | **Not met**: AVR `sendRaw` writes `${token}\r` with no CR/LF filtering · class 5 | `avr-driver.ts:458` | 1 + 2 | CT-SEC-03 | DEV-015 |
| DRV-SEC-05 | Protocol parsers treat every byte as untrusted: bounded buffers, length checks, no unbounded growth. | M | ALL | Partially implemented · class 4 (known open: HEOS discovery buffer, `TODO.md`) | Security standard §6 | 2 | CT-SEC-04 | — |
| DRV-SEC-06 | All physical LAN sockets are owned by `supreme-lan` (ADR 0022). | M | ALL | Partially implemented · class 5 (structural guard open in `TODO.md`) | ADR 0022 | 2 | CT-SEC-08 | — |
| DRV-SEC-07 | High or Critical dependency vulnerabilities fail CI. | M | PLAT | **Not met**: `pnpm audit ... || true`; Trivy `exit-code: "0"` · class 5 | `.github/workflows/ci.yml:98,109` | 1 | CT-SEC-06 | DEV-016 |
| DRV-SEC-08 | No external or third-party driver can be loaded, installed, uploaded or published. | M | PLAT | Implemented by absence (no loader exists) · class 4. `DriverChannel` still lists `community`, `certified`, `beta` (removal planned) | `packages/domain-model/src/drivers.ts:27` | 1 (schema) + 4 | CT-SEC-07 | DEV-017 |

### 3.8 Configuration and compatibility (authority: §8)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-CFG-01 | Manifests validate against the `DriverManifest` schema. | M | ALL | Implemented · class 1 | `drivers/sdk/src/index.ts` `defineManifest`, `createBundle` | 1 | CT-CFG-01 | — |
| DRV-CFG-02 | Driver configuration is validated against the manifest `configSchema` before it is stored. | M | CFG | Implemented · class 1 | `driver-manager.ts:214`, `config.ts` `validateDriverConfig` | 1 + 2 | CT-CFG-02 | — |
| DRV-CFG-03 | Configuration is versioned. A driver upgrade migrates configuration with a tested migration and never silently drops or reinterprets an integrator's settings. | M | CFG | **Not implemented**: configuration carries over verbatim (`driver-manager.ts:264`); no config version · class 5 | — | 2 | CT-CFG-03 | — |
| DRV-CFG-04 | `compat.hubMinVersion` is enforced at install, update and rollback. | M | PLAT | **Not implemented** (displayed only) · class 5 | `driver-manager.ts:169` | 1 | CT-CFG-04 | — |
| DRV-CFG-05 | Driver configuration and bindings are included in backup and restored intact. | M | PLAT | Unverified. Backup dumps every public table (`services/backup/src/index.ts`); a driver-specific restore test was not found. The backup signing key is ephemeral (`TODO.md` Critical) · class 5 | — | 2 | CT-CFG-05 | — |
| DRV-CFG-06 | A rollback either keeps configuration compatible with the older driver or refuses with a clear error. | M | PLAT | **Not implemented** · class 5 | — | 2 | CT-CFG-06 | DEV-020 |
| DRV-CFG-07 | Configuration resolves through exactly three scopes in fixed precedence: binding (per device and capability) over instance (`InstalledDriver.config`) over fleet default (deployment-provided). The scope that supplied each effective value is visible in diagnostics, without revealing secret values. | M | CFG | Partially implemented: instance config plus a fleet fallback for Casambi only; binding config is an untyped map with no defined precedence; the source scope is not exposed · class 5 | `installer-context.ts:2038-2041`; `config.ts:38-46`; `driver.ts:51-52` | 2 | CT-CFG-07 | — |
| DRV-CFG-08 | A fleet default is never written into instance configuration and never presented as an integrator-set value; changing it takes effect without editing instance records. | M | CFG | Implemented (Casambi, the only fleet default) · class 2 | `driver-manager.ts:207-217`; `config.test.ts:88-135` | 2 | CT-CFG-08 | — |
| DRV-CFG-09 | Binding-level configuration is validated against a schema the driver declares before it is stored; unknown keys and out-of-range values are rejected with a field-level error. | M | ALL | **Not implemented**: `ProtocolBinding.config` is `Record<string, unknown>` and `DriverManifest` declares no binding schema · class 5. Out-of-baseline: uncommitted work on the Modbus branch validates Modbus binding config inside the driver's `bind()`, not through a declared schema (DEV-001); it does not change this status | `driver.ts:51-52`; `packages/domain-model/src/drivers.ts` `DriverManifest` | 1 + 2 | CT-CFG-09 | — |

### 3.9 Validation, evidence and release (authority: [Driver-Validation-and-Certification-Standard.md](./Driver-Validation-and-Certification-Standard.md), [Driver-Protocol-Evidence-Standard.md](./Driver-Protocol-Evidence-Standard.md))

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-VAL-01 | Each driver has unit, parser/serializer and transport-integration tests (Validation standard layers 1, 2, 4). | M | ALL | Partially implemented: every one of the 23 classes has at least one test file; layer coverage is not assessed · class 2 (partial) | [`../drivers.md`](../drivers.md) inventory | 2 | MV-05 | — |
| DRV-VAL-02 | A driver conformance suite runs every DRV-RES and DRV-STATE automated check against every driver class, with a completeness check that fails when a class has no harness. | M | PLAT | **Planned** · class 5 | — | 2 | CT-META-01 | — |
| DRV-VAL-03 | Every validation-level claim cites matching evidence. Simulated evidence is never labelled physical. | M | PLAT | Policy only: a documented rule in this Proposed standard, not in force (§2.1) · class 5 | this standard | 4 | MV-06 | DEV-027 |
| DRV-VAL-04 | KNX has a protocol-level simulator meeting the Validation standard §5. | C: the driver speaks KNXnet/IP | KNX | **Planned** · class 5. No KNX simulator exists; in-test fakes are not equivalent | `knx/supreme-knx-driver.test.ts` `FakeKnxProvider` | 2 | CT-VAL-01 | — |
| DRV-EVID-01 | Every driver has a protocol evidence record following the template. | M | ALL | **Planned** · class 5. The template exists; no records yet. Existing research is indexed in `drivers.md` | [evidence/_TEMPLATE.md](./evidence/_TEMPLATE.md) | 4 + 2 (presence check) | CT-EVID-01 | — |
| DRV-EVID-02 | Every protocol claim in an evidence record carries its evidence class. | M | ALL | Policy only: a documented rule in this Proposed standard, not in force (§2.1) · class 5 | Evidence standard §2 | 4 | MV-07 | — |
| DRV-REL-01 | The trust anchor for shipped driver code is the signed release artifact: Ed25519 (or OpenPGP) signature plus SHA-256 verification at install. | M | PLAT | Implemented · class 1 at install (unsigned releases refused unless `SUPREME_ALLOW_UNSIGNED_RELEASE=1`) | `.github/workflows/release.yml` sign job; `infra/native-linux/lib/deploy-steps.sh:335-400` | 1 | CT-REL-01 | — |
| DRV-REL-02 | Keys generated at Hub boot never establish release or driver trust in production. | M | PLAT | **Not met**: the Driver Manager always trusts a boot-generated `"supreme-dev-store"` key and a self-signed in-memory catalog · class 5 | `installer-context.ts:451-458` | 1 | CT-REL-02 | DEV-018, DEV-019 |
| DRV-REL-03 | `official` is the only valid driver channel. | M | PLAT | Partially implemented: all 17 manifests are `official`; the enum and the web client still model `community`, `certified`, `beta` · class 5 | `drivers.ts:27`; `apps/web-homeowner/src/extensions.tsx` | 1 | CT-SEC-07 | DEV-017 |
| DRV-REL-04 | A driver may be described as "certified" only with an approved certification record. | M | PLAT | Policy only: a documented rule in this Proposed standard, not in force (§2.1) · class 5. **No driver is certified.** | Validation standard §7 | 4 + 2 (CI presence check) | CT-REL-03 | — |
| DRV-REL-05 | Every release passes the production-blocking gates in §9, or carries a recorded exemption under §9.7. | M | PLAT | Planned · class 5 (no gate is automated yet) | §9 | 2 (CI) + 4 | CT-REL-04 | — |

### 3.10 Discovery (authority: §5.7)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-DISC-01 | Every discovered device carries an identity, (driver-instance identity, protocol-native identifier), that is identical across scans, Hub restarts and upgrades for the same physical device and distinct for different physical devices. | M | DISC | Partially implemented: discovery results are de-duplicated by (runtime protocol, `backendId`); the runtime protocol of a secondary instance changes when the primary is uninstalled (DRV-INST-01) · class 5 | `commissioning/src/index.ts:179-181`; `installer-context.ts:2078-2084` | 2 | CT-DISC-01 | DEV-024 |
| DRV-DISC-02 | Discovery never presents an already-commissioned device as new, and never hides a different physical device as already commissioned. | M | DISC | **Not met** with more than one instance: the "already commissioned" filter uses a global index keyed by bare `backendId`, so another instance's same-numbered unit is hidden (documented in code as a known limitation) · class 5 | `commissioning/src/index.ts:184-198`; `registry.ts:26,38,80` | 2 | CT-DISC-02 | DEV-025 |
| DRV-DISC-03 | Discovery is read-only: it sends no message that changes device state or configuration, and it binds nothing. | M | DISC | Unverified per driver · class 5 | `driver.ts:95` `discover()` | 2 | CT-DISC-03 | — |
| DRV-DISC-04 | A capability offered by discovery is one the driver can command or observe for that device, as declared by the device, its configuration or the evidence record; none is fabricated. | M | DISC | Unverified per driver · class 5 | `adapter.ts:45-58` `DiscoveredDevice` | 2 | CT-DISC-04 | — |
| DRV-DISC-05 | Discovery reports each driver's result as `complete`, `failed` or `timed_out`, with the error; a failed or timed-out driver's partial results are never presented as complete. | M | PLAT | Partially implemented: per-driver `complete`/`failed` with error; no timeout state because there is no per-driver timeout (DRV-ISO-01) · class 5 | `native-adapter.ts:303-320` | 2 | CT-DISC-05 | DEV-009 |

### 3.11 Multiple instances of one driver (authority: §5.8)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-INST-01 | Each driver instance has a runtime identity that never changes for the life of the instance; adding or removing a sibling instance does not change it. | M | MULTI | **Not met**: the first instance by install order registers under the bare protocol, others under `<protocol>#<installedId>`; uninstalling the first renumbers a survivor onto the bare string · class 5 | `installer-context.ts:2078-2084`, `:3159-3165` | 2 | CT-INST-01 | DEV-024 |
| DRV-INST-02 | Instances share no mutable state: configuration, credentials, bindings, state cache, subscriptions and connections are per instance; reconfiguring, disabling, failing or uninstalling one instance does not change another's state, availability or command outcomes. | M | MULTI | Partially implemented: each instance is a separate driver object with its own config; the SIL reverse index is shared (DRV-INST-03); isolation is otherwise Unverified · class 5 | `installer-context.ts:2078-2084`; `registry.ts:26` | 2 | CT-INST-02 | DEV-025 |
| DRV-INST-03 | Every persisted and in-memory index of protocol-native addresses is scoped by driver instance. | M | MULTI | **Not met**: the SIL reverse index (`backendId` → device) is a single global map · class 5 | `registry.ts:26,38`; `commissioning/src/index.ts:186-196` (code comment) | 2 | CT-INST-03 | DEV-025 |
| DRV-INST-04 | All instances of one driver key run the same driver code and report the same version. | M | MULTI | Implemented by construction: driver code is compiled into the Hub release, and the Driver Manager moves every instance's recorded version together · class 4 (no check) | `driver-manager.ts:270-316` | 4 | MV-09 | — |

### 3.12 Versioning and migration (authority: §8)

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-VER-01 | Every persisted driver-owned data shape (instance configuration, binding address and configuration, provider records) carries a version or is covered by a named migration, and every change to it ships with a forward migration tested on a fixture of the previous version. | M | PLAT | Partially implemented: SQL table changes use named migrations recorded in `schema_migrations`; JSON payloads inside rows (instance config, binding config) carry no version · class 5 | `services/persistence/src/migrate.ts:43-60`; `driver-manager.ts:264` | 2 | CT-VER-01, CT-CFG-03 | — |
| DRV-VER-02 | A driver change that alters the meaning or format of a persisted binding address migrates existing bindings, or refuses to bind them with an explicit per-device error. It never silently binds an address to different hardware. | M | ALL | **Not implemented** · class 5. Known pending case: instance-scoping of persisted `backendId` (deferred in code) | `commissioning/src/index.ts:186-196` | 2 | CT-VER-01 | — |
| DRV-VER-03 | A rollback to a version that cannot read the persisted binding or provider-record format refuses with a clear error, before changing anything. | M | PLAT | **Not implemented** · class 5 | — | 2 | CT-VER-03 | — |
| DRV-VER-04 | The version recorded and displayed for an installed driver is the version of the code actually running. No operation changes the displayed version without changing the code. | M | PLAT | **Not met**: `update()` and `rollback()` change only the recorded version label of every instance; driver code changes only with a Hub release · class 5 | `driver-manager.ts:277-316` | 1 + 2 | CT-VER-02 | DEV-020 |

### 3.13 Framework governance (authority: §0.3, [Conformance specification](./Driver-Conformance-Test-Specification.md))

| ID | Requirement | M/C | Applies to | Current at baseline | Evidence @ `dd71f64` | Target | Verification | Deviation |
|---|---|---|---|---|---|---|---|---|
| DRV-GOV-01 | Every requirement in this register maps to at least one conformance test (CT) or a manual verification entry (MV) that states why it cannot yet be automated; every requirement whose status is Not met maps to a deviation (DEV); every expected-failure entry in the conformance suite names a DEV. | M | PLAT | **Planned** (the lint) · class 5. This revision was checked by an out-of-repository script on 2026-12-08 and again on 2026-12-09 (§10.3); a one-off check is not a control | this register; [DEVIATION-REGISTER.md](./DEVIATION-REGISTER.md) | 2 | CT-META-02 | — |

---

## 4. Architecture and SDK

1. **One seam.** `INativeProtocolDriver` is the only driver contract. A driver translates Supreme
   capability commands to its wire protocol and normalizes wire traffic back into Supreme state. Nothing
   above the SIL sees a protocol identifier (DRV-ARCH-01).
2. **Two lifecycles, kept separate.** The protocol-instance lifecycle (one driver instance serving many
   devices: connect, register, rebind, disconnect) and the per-device lifecycle (bind, ready, unbind)
   are different scopes with different triggers. See [Driver-Lifecycle.md](../architecture/Driver-Lifecycle.md)
   for the explanation. The **requirements** are §5 of this document.
3. **Shared transport ownership.** When several devices share one physical link (HEOS
   one-socket-many-players, AVR zones, KNX bus, MQTT broker), the driver owns the link, counts its
   references, and releases it only with the last binding (DRV-RES-02). LAN sockets are owned by
   `supreme-lan` (DRV-SEC-06).
4. **Concurrency and ordering.** Commands to one device and capability are applied in issue order. A
   newer absolute command supersedes an older one that has not yet been sent. Detail is in the
   State-and-Command standard §7.
5. **Optional members.** An optional interface member is implemented only when the protocol genuinely
   supports it. It is never stubbed to "complete the interface". `unbind` becomes **required** once every
   driver passes DRV-VAL-02 (DEC-015, Proposed; DRV-RES-01 target).
6. **Backward compatibility.** Interface changes follow §0.3. Additive optional members come first; a
   member becomes required only after every implementation and test fake conforms.

## 5. Lifecycle, readiness and availability

### 5.1 What is enforced today

`DriverLifecycleController` (`services/integration-layer/src/protocols/lifecycle.ts`, 18 states) is a
tested helper with **no production use**. Do not describe it as an enforced lifecycle. What is actually
enforced today:

- `manages()` returns true after `bind`;
- some drivers check their own link-ready flag before writing (AVR, HEOS);
- the instance lifecycle stages in `installer-context.ts` (`DriverLifecycleStage`) are observational
  diagnostics.

### 5.2 Readiness contract (DRV-LIFE-01, Planned)

A device is **operational** only when all of the following hold, each tracked separately:

| Condition | Meaning | Applies when |
|---|---|---|
| `transport` | The link or session the device depends on is established | Always |
| `authenticated` | Protocol-level authentication or pairing has succeeded | The protocol authenticates |
| `bound` | `manages(deviceId)` is true | Always |
| `capabilitiesKnown` | Capabilities are declared by the manifest or binding, or discovered from the device | Always |
| `synchronized` | A post-connect state read has completed, or the protocol has no read and this is declared | Always |
| `feedback` | A declared feedback path exists and has delivered within its freshness bound, or the control declares `feedback: "none"` | Always |

A driver with no way to distinguish a condition declares this in its evidence record. It never reports
the condition as met by default.

### 5.3 Resource ownership and cleanup

DRV-RES-01 to DRV-RES-06. The normative detail of `unbind()` is incorporated by reference from
[Driver-SDK.md § Contract details for `unbind()`](../architecture/Driver-SDK.md#contract-details-for-unbind).
The patterns are in [Resource-Cleanup.md](../architecture/Resource-Cleanup.md).

### 5.4 Availability (DRV-AVAIL-01..03, Not implemented)

- Availability values: `online` (readiness `transport` and `bound` hold and the device is responsive),
  `offline` (the device or its link is known to be down), `unavailable` (the Hub cannot determine the
  device's condition, for example because the driver is not running).
- **Detection latency bounds** (maximum time from the real fault to the availability change):
  - Persistent transport (TCP, tunnelling, WebSocket): **≤ 60 s**, or ≤ 2× the protocol heartbeat
    interval where the protocol has one, whichever is smaller.
  - Polled protocols: after **≤ 3 consecutive failed polls**.
  - Event-only protocols with no liveness signal: declared `unavailable`-capable only. The evidence
    record must say that loss is undetectable, and the UI must not claim `online` with certainty.
- **Recovery:** `offline` → `online` only after a successful post-reconnect synchronization
  (DRV-STATE-07). A reconnected transport alone is not enough.
- **Isolation:** DRV-AVAIL-03. A shared gateway fault affects only the devices that depend on it.
- Each driver's actual thresholds are recorded in its evidence record (§ Availability).
- **One owner.** Two availability signals exist today and neither tracks liveness: `Device.status`
  (always `online`) and the ADR-0023 provider lifecycle state (`ONLINE` on bind success, never
  `OFFLINE`). The availability work (DRV-AVAIL-01) must make one of them authoritative and derive or
  retire the other. It must not add a third. The proposed owner and derivation are in §5.5.

### 5.5 Availability dimensions and ownership (DRV-AVAIL-04, -05; DEC-006 Proposed)

Availability is derived, never set directly. Three dimensions are recorded separately for every
device, because each changes for different reasons and conflating them produces false signals (today
`ONLINE` means "bind returned", not "device reachable"):

| Dimension | Values | Changed by | Never changed by |
|---|---|---|---|
| **Lifecycle** (administrative) | `registered`, `active`, `disabled`, `removed` | Commissioning, driver-instance enable/disable/uninstall, device removal | Network events |
| **Binding** (progress) | `unbound`, `binding`, `bound`, `error` | The binding engine, per capability; the device value is the least-progressed required capability | Liveness |
| **Connectivity** (liveness) | `reachable`, `unreachable`, `unknown` | Driver liveness evidence within the §5.4 bounds; `unknown` at Hub start and whenever no evidence exists | Bind success alone |

Derived availability (`Device.status`), evaluated in this order:

| Condition | `Device.status` |
|---|---|
| lifecycle ≠ `active`, or binding ≠ `bound` | `unavailable` |
| connectivity = `unreachable` | `offline` |
| connectivity = `reachable` **and** readiness (§5.2) holds | `online` |
| anything else (including connectivity `unknown`) | `unavailable` |

Rules:

1. **One writer.** One component owns the three dimensions and is the only writer of the derived value.
   The proposed owner is the provider registry (ADR-0023), extended so connectivity and binding are
   separate fields rather than values of one state enum. The design, its migration and its open
   questions are in draft [ADR 0026](../architecture/adr/0026-device-availability-ownership.md). It
   stays **Proposed** until implementation and migration implications are reviewed (DEC-006).
2. **Consumers read the derived value only** (DRV-AVAIL-05). `unavailable` is never shown or reported
   as online, and connectivity `unknown` is never shown as `online`.
3. **Restart:** after a Hub restart connectivity starts at `unknown` for every device; a persisted
   `ONLINE` from before the restart is not evidence of liveness.

### 5.6 Driver-instance lifecycle (DRV-LIFE-03 to -06)

A driver **instance** is one `InstalledDriver` record and the driver object it runs. Each operation
must leave the persisted record and the running state consistent, or fail (DRV-LIFE-03):

| Operation | Required observable result | Baseline behaviour (`dd71f64`) |
|---|---|---|
| Install | Record persisted; if configuration is complete, the stack is running and `ready`, or the operation fails naming the cause | Start failure is logged and the call returns success with `status: "active"` (`installer-context.ts:3112-3122`); the registry view later shows `error` (`:1822`). DEV-026 |
| Configure | Validated (DRV-CFG-02, -09), persisted, and applied to the running stack, or rejected with field-level errors | Validation implemented (`driver-manager.ts:210-218`); re-application not separately verified |
| Enable | Stack started; previously bound devices rebound without re-commissioning | `setEnabled` plus re-registration (`installer-context.ts:3104-3109`) |
| Disable | Stack stopped and its resources released (DRV-RES-03); devices, bindings and configuration kept; devices `unavailable` (DRV-LIFE-04) | Stack stopped; devices kept; availability not updated (DEV-005) |
| Update / rollback | Governed by §8 items 8–9 (DRV-VER-03, -04) | Version label only (DEV-020) |
| Uninstall | All owned records removed with no orphan row; references from scenes, automations and keypad mappings reported (DRV-LIFE-05) | Devices and per-capability bindings removed (`installer-context.ts:3127-3165`); provider records, pending devices and references Unverified |
| Hub restart | Every enabled, configured instance re-registered and every persisted binding re-bound before `ready`; per-binding failures reported (DRV-LIFE-06) | `restoring_bindings` and `rebinding_devices` stages exist (`installer-context.ts:282-293`); per-binding reporting Unverified |

The per-device lifecycle helper `DriverLifecycleController` remains unused (§5.1). This section does not
make it required.

### 5.7 Discovery (DRV-DISC-01 to -05)

1. **Identity** (DRV-DISC-01): a discovered device is identified by (driver-instance identity,
   protocol-native identifier). The driver's evidence record names the protocol-native identifier and
   states its stability across device reboot, firmware update and re-addressing, with evidence.
2. **No false "new", no false "known"** (DRV-DISC-02): the "already commissioned" test uses the same
   instance-scoped identity. Today it uses a global index keyed by bare `backendId` (DEV-025).
3. **Read-only** (DRV-DISC-03): discovery may query but never write device state or configuration.
   A protocol whose discovery requires a state-changing step (for example a pairing mode) declares it
   in the evidence record, and that step runs only on an explicit installer action, never in a scan.
4. **Truthful capabilities** (DRV-DISC-04).
5. **Bounded and reported** (DRV-DISC-05, DRV-ISO-01): each driver's scan runs under its own timeout,
   independently of the others, and reports `complete`, `failed` or `timed_out`.

### 5.8 Multiple instances of one driver (DRV-INST-01 to -04)

The baseline supports more than one instance per manifest key (`install(..., { asNewInstance })`,
`driver-manager.ts:221-268`). Requirements:

1. **Stable runtime identity** (DRV-INST-01): derived from the instance's own immutable ID, never from
   install order. Today a survivor is renumbered when the first instance is uninstalled (DEV-024).
2. **Isolation** (DRV-INST-02): nothing mutable is shared between instances.
3. **Instance-scoped addresses** (DRV-INST-03): every index from protocol-native address to device is
   scoped by instance. Today the SIL reverse index is global (DEV-025). Scoping persisted addresses is a
   binding-format change and falls under DRV-VER-02.
4. **One code version per key** (DRV-INST-04).

## 6. Health and fault isolation

1. **Critical conditions are never averaged away** (DRV-HEALTH-01). A verdict is `error` whenever
   transport or authentication is down, or feedback is missing beyond its freshness bound, regardless of
   any score.
2. **A score is a summary, not evidence.** Diagnostics always expose the underlying conditions and
   counters next to any score.
3. **Device health ≠ gateway health.** A gateway or shared link has its own health. A device inherits a
   gateway fault but does not, by itself, mark the gateway unhealthy.
4. **Half-open connections.** A persistent transport must detect a silent peer, by heartbeat or an
   application-level probe, within the §5.4 bound. TCP keepalive defaults alone do not satisfy this.
5. **Isolation** (DRV-ISO-01/02). Discovery, command and refresh calls into a driver are bounded by
   timeouts, and discovery runs drivers independently.
6. **`services/protocols/src/core/` status (DEC-012, Proposed: audit before integrate, refactor or
   remove):**

   | Module | Production importers at the baseline |
   |---|---|
   | `pipeline-stages.ts` | Casambi receive pipeline and certification, KNX discovery pipeline: **in use** |
   | `driver-health-engine.ts` | none (does not meet DRV-HEALTH-01) |
   | `driver-metrics-engine.ts` | none |
   | `event-bus.ts` | none |
   | `packet-recorder.ts` | none |
   | `capability-engine.ts` | none |

   Until the dependency audit concludes, no new code may adopt `computeDriverHealth` for availability or
   health decisions.

## 7. Diagnostics and observability

1. **Structured errors** (DRV-DIAG-04): driver errors are categorized (transport, authentication,
   protocol, unsupported, validation, timeout, device-reported) and surfaced as `SupremeError` codes with
   an actionable message for integrators.
2. **Events and traces** (DRV-DIAG-06): connection and reconnection events and command lifecycle
   traces carry timestamps and a correlation identifier linking request → dispatch → response → outcome.
3. **Protocol traces** are off by default, bounded (DRV-DIAG-02), and redacted before they are recorded
   (DRV-DIAG-03, Security standard §5).
4. **Snapshots and support bundles** contain only redacted data, carry a capture timestamp and driver
   version, and are exportable only through server-side authorized routes (DRV-SEC-03).
5. **Retention:** in-memory diagnostic buffers are cleared on restart. Any persisted diagnostic data
   needs a documented retention limit before it is introduced.

## 8. Configuration and compatibility

1. **Manifest schema** (DRV-CFG-01): `DriverManifest` (`packages/domain-model/src/drivers.ts`) is the
   source of truth.
2. **Configuration validation** (DRV-CFG-02) is enforced on configure.
3. **Versioning and migration** (DRV-CFG-03): a manifest whose `configSchema` changes incompatibly must
   ship a configuration version bump and a migration that is tested on a fixture of the previous
   version. A field is never silently dropped. A removed field is preserved and reported.
4. **Compatibility declarations:** the evidence record states supported hardware models, firmware
   ranges and protocol versions, each with its evidence class. `compat.hubMinVersion` is enforced
   (DRV-CFG-04).
5. **Upgrade, downgrade and rollback** (DRV-CFG-06): a rollback keeps or migrates configuration, or
   refuses. Driver code itself changes only with a release artifact (DRV-REL-01). The Driver Manager's
   `update()` and `rollback()` currently change only a recorded version label
   (`driver-manager.ts:277-300`). That must not be described as a code update.
6. **Backup** (DRV-CFG-05): driver configuration and bindings are restorable from backup.
7. **Configuration scopes and precedence** (DRV-CFG-07 to -09):

   | Scope | Where it lives | Validated by | Precedence |
   |---|---|---|---|
   | Binding | `ProtocolBinding.config`, per device and capability | A binding schema the driver declares (DRV-CFG-09; none exists at the baseline) | Highest |
   | Instance | `InstalledDriver.config` | Manifest `configSchema` (DRV-CFG-02) | Middle |
   | Fleet default | Deployment-provided values (`ConfigFallbacks`; Casambi only at the baseline) | Manifest `configSchema` | Lowest; never persisted into the instance (DRV-CFG-08) |

   No other source (environment variable read inside a driver, hardcoded default that differs from the
   schema default) may supply a configuration value. A fleet default that carries a credential conflicts
   with DRV-SEC-02 (DEV-013).
8. **Versioning of persisted driver data** (DRV-VER-01 to -03): instance configuration, binding
   addresses and configuration, and provider records are versioned data. A change to their format or
   meaning ships with a forward migration tested on a fixture of the previous version, and a rollback
   that cannot read the current format refuses before changing anything.
9. **Version truth** (DRV-VER-04, DRV-ARCH-04): the version shown for an installed driver is the version
   of the code running. Because driver code ships only inside the signed Hub release (DEC-007), the
   Driver Manager's `update()` and `rollback()` must either be removed or be limited to selecting among
   versions that the running release actually contains.

---

## 9. Production-blocking release gates

These five gates block a production release. Each is defined once, here. The Validation standard's
release process (§8 there) evaluates them.

**Current state, stated plainly:** no gate is automated at the baseline. The known failures named in each
gate's *Current status* mean **every gate currently fails**. Until a gate is automated it is evaluated
by manual review against its acceptance criteria and recorded in the release record (Validation
standard §8). "Not evaluated" is not an allowed outcome.

### 9.1 RG-1 — False state reporting

| | |
|---|---|
| **Protects against** | The Hub, automations, voice, HomeKit or a client treating a value no device reported as the device's real state |
| **Covers** | DRV-STATE-01, -02, -03, -04, -05, -06, -07; DRV-CMD-01, DRV-CMD-06 |
| **Evidence required** | Conformance suite results per driver class; `knx-state-provenance.e2e.test.ts` (or its successors) results; the list of `moving`/unknown encodings per driver |
| **Acceptance criteria** | (a) 100% of state events emitted by every driver class under its conformance harness carry `provenance`. (b) With the harness device **silent**, every command produces zero `observed` events. (c) With the harness device **reporting**, the reported value arrives as `observed`. (d) No definite value is emitted for a field the protocol does not report (static list in the State standard §4.3 is empty or justified per entry by evidence). (e) The Hub gate e2e tests pass. |
| **Conformance tests** | CT-STATE-01 (a), CT-STATE-02 (b), CT-STATE-03 (c), CT-STATE-04 (d), CT-STATE-07 (e); CT-STATE-05, CT-STATE-06, CT-CMD-03, CT-CMD-04. Pass criteria: [conformance specification](./Driver-Conformance-Test-Specification.md) |
| **Enforcement mechanism** | Target: class 1 (`provenance` required on driver-emitted events) + class 2 (conformance suite, DRV-VAL-02). Today: class 4 (manual review). |
| **Failure consequence** | The release is blocked. Or, under §9.7, the failing driver is excluded or shipped disabled, with a recorded exemption. A failing driver can never be labelled L1 or higher. |
| **Current status** | **Fails.** Modbus and DALI emit commanded values as observed; 21 classes declare no provenance; 8 hardcoded `moving: false` sites. |
| **Deviations** | DEV-001, DEV-002, DEV-003, DEV-004, DEV-010 ([deviation register](./DEVIATION-REGISTER.md)) |

### 9.2 RG-2 — Unsafe resource cleanup

| | |
|---|---|
| **Protects against** | Leaked timers, sockets and subscriptions; deleting one device disturbing another; ghost state after removal |
| **Covers** | DRV-RES-01 … DRV-RES-06 |
| **Evidence required** | Conformance suite cleanup results per driver class, including handle accounting by the harness transport |
| **Acceptance criteria** | For every driver class: (a) `unbind` twice and `unbind` of an unknown device do not throw; (b) immediately after `unbind`, `manages()` is false and `getState()` is null for every capability; (c) with two devices sharing a resource, unbinding one leaves the other fully functional (a command and a state update succeed), and unbinding the second releases the resource; (d) rebind on the same instance behaves like a fresh bind; (e) after `disconnect()`, the harness reports zero open handles (sockets, timers, listeners) attributable to the driver; (f) after an `onState` unsubscribe, the listener receives nothing. |
| **Conformance tests** | CT-RES-01 (a), CT-RES-02 (b), CT-RES-03 (c), CT-RES-04 (d), CT-RES-05 (e), CT-RES-06 (f); CT-RES-07. Pass criteria: [conformance specification](./Driver-Conformance-Test-Specification.md) |
| **Enforcement mechanism** | Target: class 2 (conformance) then class 1 (`unbind` required). Today: class 2 for 8 drivers' `unbind` tests, class 4 otherwise. |
| **Failure consequence** | The release is blocked, or the failing driver is excluded under §9.7. |
| **Current status** | **Fails / unproven** for 15 of 23 classes (no `unbind` test); no handle-accounting check exists for any driver. |
| **Deviations** | none recorded; 15 of 23 classes are unproven (no `unbind` test) ([deviation register](./DEVIATION-REGISTER.md)) |

### 9.3 RG-3 — Authorization bypass

| | |
|---|---|
| **Protects against** | A user operating devices, reading diagnostics or injecting wire traffic beyond their role |
| **Covers** | DRV-SEC-03, DRV-SEC-04, and authorization on driver install, configure, update, rollback, enable and credential fields |
| **Evidence required** | An authorization-matrix e2e test over every driver-related route × every `UserType` role (`master`, `admin`, `homeowner`, `family`, `child`, `guest`, `staff`, `installer`, `service_engineer`, `developer`; `packages/domain-model/src/users.ts`) × Developer Mode on/off |
| **Acceptance criteria** | (a) Every route in the matrix returns the decision the Security standard §3 assigns to that role, and nothing broader. (b) Raw command, trace, diagnostic export and KNX feedback diagnostics are refused when server-side Developer Mode is off, for every role. (c) Raw tokens containing CR, LF or any other control character are rejected. (d) No response body contains a secret field value (DRV-SEC-01). |
| **Conformance tests** | CT-SEC-02 (a)(b), CT-SEC-03 (c), CT-SEC-05 (d). Pass criteria: [conformance specification](./Driver-Conformance-Test-Specification.md) |
| **Enforcement mechanism** | Target: class 2 (authz matrix e2e). Today: class 5. |
| **Failure consequence** | The release is blocked. No exemption is permitted for RG-3 (§9.7). |
| **Current status** | **Fails.** The raw-command route is gated by `control` permission only; Developer Mode is enforced client-side only; AVR accepts embedded CR/LF. |
| **Deviations** | DEV-014, DEV-015 ([deviation register](./DEVIATION-REGISTER.md)) |

### 9.4 RG-4 — Unverified artifacts

| | |
|---|---|
| **Protects against** | Shipping or installing driver code whose origin and integrity are not proven, or presenting self-signed data as release trust |
| **Covers** | DRV-REL-01, -02, -03; DRV-ARCH-04 |
| **Evidence required** | The release workflow's signature job output; install-time verification logs; a version-consistency report (manifest versus driver-reported version); a Driver Manager trust configuration report |
| **Acceptance criteria** | (a) The release artifact is signed (Ed25519 preferred) and its SHA-256 sidecar matches. (b) The production installer refuses an unsigned or mismatching artifact (no `SUPREME_ALLOW_UNSIGNED_RELEASE`). (c) In a production build, the Driver Manager trusts no key generated at boot. (d) Every manifest uses channel `official`. (e) Every manifest version equals the corresponding driver's reported version. (f) No driver is labelled "certified" without an approved certification record (DRV-REL-04). |
| **Conformance tests** | CT-REL-01 (a)(b), CT-REL-02 (c), CT-SEC-07 (d), CT-VER-02 (e), CT-REL-03 (f). Pass criteria: [conformance specification](./Driver-Conformance-Test-Specification.md) |
| **Enforcement mechanism** | (a)(b) class 1 today (`deploy-steps.sh`). (c)–(f) target class 1/2; today class 5. |
| **Failure consequence** | The release is blocked. No exemption is permitted for (a), (b) or (c). |
| **Current status** | **Partially passes:** (a)(b) implemented. (c) fails (`installer-context.ts:451-458`). (d) passes for manifests but the enum still permits other channels. (e) fails (Devialet). (f) passes (no driver is labelled certified). |
| **Deviations** | DEV-017, DEV-018, DEV-019, DEV-020, DEV-021 ([deviation register](./DEVIATION-REGISTER.md)) |

### 9.5 RG-5 — Inadequate device availability monitoring

| | |
|---|---|
| **Protects against** | A dead device or gateway shown as online; automations and users acting on a device the Hub cannot reach |
| **Covers** | DRV-AVAIL-01, -02, -03, -04, -05; DRV-HEALTH-01; DRV-ISO-02 |
| **Evidence required** | Availability fault-injection test results per driver (and simulator results for KNX once DRV-VAL-04 exists); the thresholds recorded in each evidence record |
| **Acceptance criteria** | (a) Killing the harness transport moves every dependent device to `offline` within the §5.4 bound. (b) Restoring it returns them to `online` only after an observed resync. (c) A single-device fault on a shared link changes only that device. (d) No health verdict reads `healthy` while any critical condition holds. (e) Availability is exposed through the Hub API and stream. |
| **Conformance tests** | CT-AVAIL-01 (a), CT-AVAIL-02 (b), CT-AVAIL-03 (c), CT-HEALTH-01 (d), CT-AVAIL-06 (e); CT-AVAIL-04, CT-AVAIL-05. Pass criteria: [conformance specification](./Driver-Conformance-Test-Specification.md) |
| **Enforcement mechanism** | Target: class 2 (conformance fault injection) + class 3 for L3/L4 claims. Today: class 5. |
| **Failure consequence** | The release is blocked, or exempted under §9.7. A driver failing RG-5 is never labelled L2 or higher. |
| **Current status** | **Fails.** `Device.status` is never updated after creation. The ADR-0023 provider lifecycle reports `ONLINE` on bind success alone and never `OFFLINE`. |
| **Deviations** | DEV-005, DEV-006, DEV-007, DEV-008 ([deviation register](./DEVIATION-REGISTER.md)) |

### 9.6 Other release checks

Architecture compliance, protocol evidence completeness, compatibility validation, performance,
documentation completeness, versioning, approval and rollback are release checks defined in the
Validation standard §8. Missing them blocks a **certification** claim. They block a release only where
the Validation standard says so.

### 9.7 Exemptions

- A release that fails RG-1, RG-2 or RG-5 may ship **only** with a written exemption approved by the
  product owner, recorded in the release record. The exemption must state: the gate; the affected
  drivers; the user-visible risk; the mitigation (for example "driver excluded", "ships disabled",
  "known-unreliable state flagged"); the owner; and an expiry no later than the next release. The
  exemption policy itself is not yet decided (DEC-016, Proposed).
- **RG-3, and RG-4 (a)(b)(c), cannot be exempted.**
- An exemption never permits a validation-level or certification claim for an affected driver.
- Each exemption is recorded in [DEVIATION-REGISTER.md](./DEVIATION-REGISTER.md) (disposition
  **Exempted**, with the release record reference) and tracked in `TODO.md`.

---

## 10. Audit verification record

### 10.1 Phase 1 findings (2026-12-08)

Findings from the Phase 1 audit (2026-12-08) were re-verified against `native-linux` at `dd71f64`
before this standard was written.

- **Reproduced:** commanded values from undeclared drivers treated as observed; `Device.status` never
  updated; boot-generated Driver Store trust; no command contract; latent KNX queue TTL; hardcoded
  `moving: false`; lifecycle controller unused; health verdict masking disconnection; client-only
  Developer Mode on the raw command route; no conformance suite; shared Casambi credentials; no
  redaction utility; sequential discovery; version drift; `hubMinVersion` unenforced; configuration not
  migrated; non-official channels in the enum; protocol-specific interface members; non-blocking
  security scans; Matter bridge state logging; documentation errors.
- **Corrected:**
  - (1) `core/pipeline-stages.ts` **is** used in production; the "whole `core/` is unused" claim was
    too broad.
  - (2) There are 17 first-party manifests, not 32.
  - (3) Seven boot-gated driver classes have no manifest; this was newly recorded as DRV-ARCH-03.
- **Newly confirmed as implemented:** release-artifact signature and checksum enforcement at install
  (DRV-REL-01); driver configuration validation (DRV-CFG-02).
- **Newly found during verification:** the ADR-0023 provider lifecycle is a second availability
  signal. `DriverBindingEngine.bind()` transitions `BOUND` → `ONLINE` immediately
  (`driver-binding-engine.ts:50-51`); the only production `transition()` calls are in that file, and
  none writes `OFFLINE`. Recorded under DRV-AVAIL-01, §5.4 and RG-5.
- **Conflicting claim not reproducible:** a `TODO.md` Completed entry (HA adapter-migration work)
  states that `Device.status` "is now reconciled from each device's owning driver's real
  connectivity". On this branch no code writes `Device.status` after creation; the
  `HaUnavailableAdapter` and `docs/architecture/Native-Backend-Implementation.md` that entry cites do
  not exist. DRV-AVAIL-01 and RG-5 are recorded against the code, not the claim (DEV-027).
  *Correction (2026-12-08):* an earlier revision said "the clone has one commit, so the claim's origin
  cannot be traced". The checkout used was a shallow clone. The full history (956 commits on `origin`
  on 2026-12-08) is reachable. Commit messages on every remote branch were searched for
  `HaUnavailable`, `Device.status` and `reconcil`: no commit introduces the claimed reconciliation, and
  neither cited file exists at the tips of `main` or `native-linux`. A content search of every
  historical revision was **not** performed, so the claim remains untraced rather than disproved.

### 10.2 Traceability of approval claims in the earlier draft

The earlier draft described itself as "Adopted" and cited "approved decisions" 1, 2, 3, 4, 6 and 8, an
unnumbered approval (`unbind` to become required) and an "owner-approved" ADR 0004 amendment. No record
of any of these approvals was found (search scope and results: [DECISIONS.md](./DECISIONS.md) § Traceability
of earlier approval claims). Every such claim is now **Proposed** (DEC-003).

### 10.3 Baseline citation re-verification (2026-12-08)

Every `file:line` citation carried over from the earlier draft (42 citations: `context.ts:984,1134,1220,1221`,
`native-adapter.ts:99`, `modbus-driver.ts:169`, `dali-driver.ts:160`, `routes/devices.ts:68,88-89,338`,
`avr-driver.ts:458`, `installer-context.ts:451,845`, `ci.yml:98,109`, `drivers.ts:27`, `devialet-driver.ts:58`,
`driver-manager.ts:169,214,264,277,345`, `catalog.ts:48`, `offline-command-queue.ts:50`, `scene-runs.ts:34`,
`stream.ts:71`, `events.ts:59`, the eight `moving: false` sites, `home-service.ts:582`, `entities.ts:125`,
`driver-health-engine.ts:56`, `driver.ts:117,164,168`, `deploy-steps.sh:335`) was checked against the baseline
for the expected token. All hold. Three needed manual confirmation because the token sits on an adjacent line:
`modbus-driver.ts:169` calls `record()`, which emits without provenance (`:217-224`); `accepted: true` is at
`routes/devices.ts:89`; the raw route's `control` check is at `routes/devices.ts:338`.

New citations added in this revision (§3.3, §3.5, §3.8, §3.10 to §3.12, §5.5 to §5.8) were read directly at
the baseline when written.

### 10.4 Conflicts with Accepted ADRs while this standard is Proposed

| Accepted ADR text | Conflicting draft position | Resolves when |
|---|---|---|
| ADR 0004 Decision: driver trust through Driver Store signatures and a certification pipeline (`lintManifest` → sandbox → scan → `signBundle`) | Trust anchor is the signed Hub release; Store signatures are not trust; certification is a per-driver record (Validation standard §8.1, DEC-007, DEC-009). The amendment appended to ADR 0004 is **Proposed** | DEC-007 and DEC-009 Accepted |
| ADR 0023: `ONLINE`/`OFFLINE` are values of the single device lifecycle state; `ONLINE` is written when bind succeeds | Lifecycle, binding and connectivity are separate dimensions; bind success is not liveness (§5.5, draft ADR 0026) | DEC-006 Accepted and ADR 0026 accepted as an amendment of ADR 0023 |
| ADR 0021 §6: plugin isolation described as architecture | Not implemented; must not be cited as a control (status note added) | No conflict once the note is accepted; ADR 0021's text is otherwise unchanged |

## 11. Change log

| Date | Change |
|---|---|
| 2026-12-08 | First draft (then labelled "Adopted"; withdrawn, see below). |
| 2026-12-08 | Phase 2 correction on branch `docs/driver-engineering-standards` (base `dd71f64`): status set to **Proposed**; evidence baseline (§0.5); five-part document set (§0.1); decision rules (§0.3, §0.4); requirement attributes and applicability tags (§2.5); register gains M/C, Applies to, Verification and Deviation columns; 27 new requirements (DRV-LIFE-03..06, DRV-AVAIL-04..05, DRV-CMD-06..09, DRV-CFG-07..09, DRV-DISC-01..05, DRV-INST-01..04, DRV-VER-01..04, DRV-GOV-01); availability dimensions (§5.5), instance lifecycle (§5.6), discovery (§5.7), multiple instances (§5.8), configuration scopes and versioning (§8 items 7–9); gate rows for conformance tests and deviations; "approved decision" labels replaced by DEC IDs (Proposed); "Implemented as policy" replaced by "Policy only"; DRV-CMD-01 and DRV-STATE-06 reworded to the four-outcome command model (DEC-005); §10 corrections and §10.3, §10.4 added. |
| 2026-12-09 | Phase 2, continued: Conformance Test Specification (81 CT, 9 MV) and draft ADR 0025 (command outcome and error contract) and ADR 0026 (availability ownership), both Proposed; Verification column completed so the register and the specification cite each other symmetrically (DRV-ISO-02 + CT-RES-03, DRV-STATE-07 + CT-AVAIL-02, DRV-CMD-07 + CT-CMD-01, DRV-VER-01 + CT-CFG-03); supporting standards and guides corrected (four-outcome vocabulary, DEC references, "at the baseline"). Nothing committed. |
