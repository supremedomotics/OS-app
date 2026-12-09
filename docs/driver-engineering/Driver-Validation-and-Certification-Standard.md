# Driver Validation and Certification Standard

> **Authority:** supporting standard under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) (§0). It governs DRV-VAL-01
> to -04, DRV-REL-04 and -05, and the release process that evaluates the production-blocking gates
> RG-1 to RG-5. **The gates themselves are defined only in master §9.** Status and enforcement class
> live only in the master register.
>
> Testing and certification are one standard because test layers produce the evidence that validation
> levels and certification consume.

---

## 1. Principles

1. Passing software tests is not hardware validation. A simulator is not hardware.
2. Every claim of a validation level cites the evidence that earns it (DRV-VAL-03).
3. A test that encodes wrong behaviour is rewritten to the correct behaviour, never deleted to make a
   change pass, and never skipped to get a green build.

## 2. Test layers

"Current" describes the fleet at the baseline `dd71f64` (master §0.5). Per-driver test files are listed in
[`../drivers.md`](../drivers.md). Pass or fail status was not re-run when this standard was written.

| # | Layer | Acceptance criteria | Current |
|---|---|---|---|
| 1 | Unit | Each codec, mapper and normalization module has tests for every capability it maps, in both directions where the mapping is bidirectional. | Partially implemented: test files exist for all 23 driver classes; per-module completeness not assessed |
| 2 | Parser and serializer | Every message type named in the evidence record has (a) a decode test from a documented or captured byte sequence (tagged with its evidence class), (b) a round-trip test where the format is symmetric, and (c) rejection tests for truncated, oversized and mistyped input that neither throw uncaught nor grow buffers without bound. | Partially implemented (for example the KNX DPT codec, AVR codec and Casambi packet replay tests); (c) not assessed |
| 3 | Driver contract (conformance) | The conformance suite (§4) passes for the driver class: all RG-1, RG-2 and RG-5 automated checks. | **Planned** (DRV-VAL-02) |
| 4 | Transport integration | The driver runs against a real in-process transport endpoint (an embedded broker, a `node:net`/`node:http` server, a real UDP socket), not a mocked client: connect, command, state report, disconnect. | Partially implemented (for example MQTT against `aedes`, AVR, HEOS, PJLink, Devialet and CoolMaster in-process servers) |
| 5 | Simulator | A protocol-level simulator (§5) exercises the unmodified production driver and its real protocol library over real sockets. | **KNX: planned** (DRV-VAL-04). PJLink has a protocol-level TCP simulator (`pjlink-simulator.ts`); Devialet has an HTTP virtual-device farm (`devialet-virtual-device.ts`, test-only). Other protocols: none. |
| 6 | Fault injection | Each of these produces the specified outcome with no crash or leak: connection refused; drop mid-session; **half-open (silent peer)**; response slower than timeout; malformed frame; duplicate and out-of-order messages; authentication failure; rate-limit or busy response. Expected outcomes: availability per master §5.4, command outcomes per State standard §7. | Partially implemented, per driver (for example the PJLink simulator offline/delay modes, the AVR reconnect tests, the Phase 3.5 silent-actuator test). Not systematic. |
| 7 | Multi-device and concurrency | With ≥ 2 devices on one shared link: concurrent commands to different devices do not interfere; commands to one device apply in issue order; removing one device leaves the other functional (RG-2 c). | Partially implemented (for example HEOS multi-pid, Yamaha zones, PJLink farm) |
| 8 | Restart and recovery | A Hub restart with persisted bindings rebinds every device. A reconnect resynchronizes state before readiness (DRV-STATE-07). | Partially implemented (binding persistence, AVR/HEOS reconnect); resync-before-ready unverified |
| 9 | Resource leak | After 100 bind/unbind cycles and 20 connect/disconnect cycles, open handles (sockets, timers, listeners) attributable to the driver return to baseline. | **Planned** |
| 10 | Security | Parser fuzzing (≥ 10,000 generated inputs per parser, no uncaught exception, bounded memory); the redaction test (Security standard §5); the authorization matrix (RG-3). | **Planned** |
| 11 | Performance and scale | Provisional targets, to be confirmed by first measurement: Hub-internal dispatch (route → driver write) p95 ≤ 100 ms; state event (driver emit → stream frame) p95 ≤ 100 ms, at the device count the evidence record declares as supported. `tools/loadtest` is the harness. | **Planned**. No verified performance evidence exists (`TODO.md` "Zero verified performance/scale evidence") |
| 12 | Physical hardware validation | A physical validation record (§6) for each model and firmware claimed. | **None performed.** The Phase 3.5 gate lists required runs (KNX switch, KNX shade, one IP media device) |
| 13 | Long-duration soak | On real hardware, ≥ 72 h continuous: zero unrecovered disconnects; every availability transition within master §5.4 bounds; resident memory growth < 10% after the first hour. | **None performed** |
| 14 | Regression | Every fixed driver defect gets a test that fails before the fix and passes after. | Implemented as convention (class 4) |

## 3. Validation levels

| Level | Name | Requires |
|---|---|---|
| L0 | Unvalidated | — |
| L1 | Software-tested | Layers 1, 2, 3 and 4 pass in CI. RG-1 and RG-2 automated checks pass. |
| L2 | Simulator-validated | L1, plus layers 5, 6 and 7 pass against a protocol-level simulator, plus the RG-5 automated checks. |
| L3 | Physically validated | L1 (L2 where a simulator exists), plus a physical validation record (§6) for each claimed model and firmware range, covering commands, feedback, availability and reconnect. |
| L4 | Production-certified | L3, plus layers 8–11 and 13, plus all production-blocking gates pass with no exemption for this driver, plus an approved certification record (§7). |

A level is held per driver and, for L3 and L4, per hardware model and firmware range.

**At the baseline every driver is formally L0.** Test files exist for all 23 classes, but L1 requires the
conformance suite (layer 3), which does not exist yet. No driver is L2, L3 or L4. No driver is
certified.

## 4. Driver conformance suite (DRV-VAL-02; planned)

The suite is specified in the
[Driver Conformance Test Specification](./Driver-Conformance-Test-Specification.md): CT and MV
identifiers, fixtures (including the per-class harness registry and its report / silent / drop /
restore / handle-accounting controls, moved there from this section), procedures, pass criteria and the
result format. This section keeps only the rules that bind the suite to this standard:

- **Location:** `services/protocols/src/conformance/` (planned).
- **Completeness:** every class implementing `INativeProtocolDriver` in `services/protocols/src` has a
  harness, or the suite fails (CT-META-01). This mirrors the Flutter static authority test pattern
  already used in `apps/new`.
- **Known failures:** while a driver fails a check, the check stays failing in an explicit, named
  expected-failure list kept in the suite and in `TODO.md`. Each entry names an Open deviation
  ([DEVIATION-REGISTER.md](./DEVIATION-REGISTER.md)). A check is never skipped or deleted. Removing an
  entry from that list requires the fix (Conformance specification §6).

## 5. KNX protocol-level simulator (DRV-VAL-04; planned)

Per DEC-014 (Proposed). The existing KNX test fakes (`FakeKnxProvider`, the stand-in `KnxConnection` in
`knx-state-provenance.e2e.test.ts`) replace the protocol library entirely. **They are not equivalent and
must not be described as a simulator.** The PJLink simulator (`pjlink-simulator.ts`, a real `net.Server`
per device with authentication, delay and offline modes) is the in-repository pattern to follow.

The simulator must:

1. Listen on real UDP sockets as a KNXnet/IP interface, so the **unmodified** production driver and
   the KNX library it uses connect to it exactly as to hardware.
2. Implement tunnelling connection management: connect request and response, connection-state
   heartbeat, tunnelling request and acknowledgement with sequence counters, disconnect. Routing
   (multicast) is optional and is declared if omitted.
3. Carry cEMI group telegrams: GroupValue_Write, GroupValue_Read and GroupValue_Response, with the DPT
   encodings the drivers use.
4. Model devices behind the interface: switch and dimmer actuators with **separate status group
   addresses**, configurable feedback delay or no feedback at all; shade actuators with travel time,
   intermediate position reports (configurable: none, periodic or final-only) and obstruction; sensors
   with periodic reports.
5. Inject faults: dropped acknowledgements; sequence errors; heartbeat loss; connection-limit refusal;
   interface reboot; silent interface (half-open); duplicate and out-of-order telegrams; another writer
   on the command address.
6. Record every frame received and sent, so tests can assert exact wire traffic.
7. Run deterministically under test (controllable clock or delays), with no network access beyond
   loopback.

Evidence produced with the simulator is `[SIM/ASSUMED]` (Evidence standard §2). Every simulator behaviour
is traceable to a `[DOC]` source or is labelled as an assumption.

## 6. Physical validation records

One record per driver × hardware model × firmware, stored under
`docs/driver-engineering/evidence/<driver-key>/physical/<record-id>.md` (planned location). Contents:

- record ID, date, tester, location;
- hardware model, firmware, interface or gateway model and firmware, network topology;
- Hub release version and driver version;
- procedure and results for: each command (outcome and observed feedback latency), unsolicited
  changes, availability loss and recovery (measured detection latency), reconnect resync, multi-device
  isolation;
- raw captures or logs (redacted per the Security standard §5) or a reference to where they are kept;
- deviations from the evidence record, and the resulting record updates.

## 7. Certification records (DRV-REL-04)

A driver may be called **certified** (L4) only with an approved certification record. Certification is
tied to the **signed Hub release** that ships the driver (DEC-007, Proposed): the certified unit is
"driver X as built into Hub release R", not a driver version on its own. Drivers are compiled into the
release artifact (§8.1); no driver is distributed separately, so a driver version alone identifies no
installable code. Independent driver packages are a future product decision; if they are introduced,
this section must be revised first.

The record lives at
`docs/driver-engineering/evidence/<driver-key>/certification-<hub-release-version>.md` (planned
location) and states:

- driver key and driver version;
- the Hub release version, the release artifact's SHA-256 checksum, and the source commit it was built
  from;
- the hardware model and firmware ranges covered, each with its physical record IDs;
- the result of each production-blocking gate (RG-1 to RG-5) for this driver; no exemption is allowed;
- results of layers 8–11 and 13;
- the open limitations carried into the certified scope;
- approver and date.

**No certification record exists at the baseline.**

## 8. Release process

### 8.1 Release trust (DEC-009, Proposed; certification scope DEC-007)

- The **signed release artifact** is the trust anchor for all driver code: an Ed25519 (preferred) or
  OpenPGP signature plus a SHA-256 checksum, verified by the production installer, which refuses
  unsigned releases. Implemented: `.github/workflows/release.yml` (sign job);
  `infra/native-linux/lib/deploy-steps.sh:335-400`.
- Drivers are compiled into that artifact. The Hub's Driver Manager catalog is **not** a distribution
  channel: its entries are built in-process from `FIRST_PARTY_MANIFESTS`, and its `update()`/`rollback()`
  change only a recorded version (master §8, item 5).
- Keys generated at Hub boot (the `"supreme-dev-store"` key, `installer-context.ts:451-458`) are **not**
  release trust. Removing that trust from production builds is required by RG-4 (c).
- Per-driver certification records (§7) attach to the release they certify.

### 8.2 Distribution channels (DEC-010, Proposed)

Only `official` drivers published by Supreme Domotics exist. `community`, `certified` and `beta` are
unsupported. Their removal from `DriverChannel` and from the web client (`extensions.tsx`) is planned as
a code change with a data check for persisted values. No integrator or third-party upload or publishing
permission exists or may be introduced.

### 8.3 Release record

Every production release has a release record (planned location: the GitHub release notes body, until
an in-repository location is chosen; DEC-018, Proposed) stating, for RG-1 to RG-5: **passed** (with evidence links) or
**failed with exemption** (master §9.7). "Not evaluated" is not permitted. Results link to the
conformance result files (Conformance specification §2), and every exemption cites a DEV entry whose
disposition is Exempted.

### 8.4 Release checks

| Check | Blocks release | Blocks certification | Evidence |
|---|---|---|---|
| RG-1 … RG-5 (master §9) | **Yes** (exemptions only per master §9.7) | Yes, no exemption | Gate evidence |
| Architecture compliance (DRV-ARCH-01..05) | No (review finding) | Yes | Review record |
| Protocol evidence record complete (DRV-EVID-01) | No | Yes | Record exists and covers Evidence standard §3 |
| Automated tests pass (layers 1–4) | **Yes**. The release workflow already gates on build, typecheck, test, e2e and performance | Yes | `release.yml` |
| Security scanning (DRV-SEC-07) | **Yes**, once scans are made blocking; currently report-only | Yes | `ci.yml` security job |
| Compatibility validation (DRV-CFG-03..06) | No | Yes | Migration tests |
| Physical hardware evidence (layer 12) | No | Yes | Physical records |
| Performance and reliability (layers 11, 13) | No | Yes | Measurements |
| Documentation complete (drivers.md row, evidence record) | No | Yes | Review |
| Package signing (DRV-REL-01) | **Yes** | Yes | Signature verification |
| Versioning consistent (DRV-ARCH-04) | **Yes** via RG-4 (e) | Yes | Version report |
| Release approval | **Yes** | Yes | Release record |
| Rollback available (previous artifact reinstallable; `infra/native-linux/update.sh` automatic rollback) | **Yes** | Yes | `infra/native-linux/tests/deployment-regression.test.sh` checks the rollback trap wiring. An end-to-end rollback run is not verified. |
