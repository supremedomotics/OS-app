# Driver Conformance Test Specification

> **Status: Proposed** (with the framework, DEC-001). Every CT below is **specified, not
> executable**: it is a written definition with no code. None has been implemented, run or passed.
> A CT becomes *executable* only when its code exists under the planned suite, and *passing* only with
> a recorded result for a named commit (§2). Until then no document, release record or status may
> cite a CT as evidence that a requirement is met.
> **No test in this specification exists as a conformance test at the baseline.** Where a related test already exists it is named under "Existing
> partial coverage"; it does not count as the CT until it runs under the harness and meets the pass
> criteria.
>
> **Authority:** part 3 of the framework ([master §0.1](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md#01-document-set)).
> This document defines **how** each requirement is verified: identifiers, fixtures, procedures and
> measurable pass criteria. It defines no requirement. Requirement text lives only in the master register
> (§3); entries here cite requirement IDs. Where a CT implements a release-gate criterion, the criterion
> is cited (for example "RG-1 (b)") and not restated.
>
> **Baseline:** `native-linux` at `dd71f64` (master §0.5).

---

## 1. Conventions

- **CT-&lt;AREA&gt;-&lt;nn&gt;** is an automated conformance test. **MV-&lt;nn&gt;** is a manual verification entry,
  used only where automation is not currently possible; each MV states why and what would make it
  automatable.
- **Scope:** *per driver class* (runs once for every class in the applicability set, through its harness),
  *platform* (runs once against the Hub), or *static* (inspects source, configuration or documents).
- **Applies to:** the applicability tags of master §2.5.
- **Pass criteria are the acceptance criteria** of the mapped requirements. A requirement with several
  CTs is met only when all of them pass for every applicable driver class.
- Every numeric bound below that comes from the master standard is cited, not restated, so it changes in
  one place.

## 2. Location and suite structure (planned)

- Driver-class tests: `services/protocols/src/conformance/` (Validation standard §4).
- Platform tests: Hub end-to-end tests in `services/gateway/src/*.e2e.test.ts`, named
  `conformance-<area>.e2e.test.ts`.
- Static tests: a conformance lint run in CI (`tools/` location to be chosen).
- Results: each run writes one machine-readable result per (CT, driver class) with: CT ID, driver class,
  pass / fail / expected-failure, the DEV ID for an expected failure, the commit tested, and the duration.
  The release record (Validation standard §8.3) cites these results.

## 3. Fixtures

| Fixture | Provides | Used by |
|---|---|---|
| **FX-HARNESS** | A per-driver-class registration that builds the **unmodified** production driver against its in-process transport (Validation standard layer 4) and declares the class's applicability tags | Every per-class CT |
| **FX-DEVICE** | A harness-controlled simulated device with modes: `reporting` (answers reads, emits feedback), `silent` (accepts writes, never reports), `refusing` (returns the protocol's explicit negative response), `ack-only` (returns a protocol acknowledgement and never reports state) | STATE, CMD, AVAIL |
| **FX-LINK** | Transport control: `drop`, `restore`, `refuse-connect`, `half-open` (peer stops responding without closing), `delay(ms)`, `malformed-frame`, `duplicate`, `reorder` | AVAIL, ISO, CMD, SEC |
| **FX-HANDLES** | Accounting of sockets, timers, intervals and listeners opened by the driver under test (wrapping `node:net`, `node:dgram`, timers and emitters in the harness) | RES |
| **FX-FRAMES** | A recorder of every frame the driver sends and receives, with each message classified as read-only or state-changing by the harness | DISC, CMD, SEC |
| **FX-CLOCK** | A controllable clock for deadlines, TTLs and latency bounds | CMD, AVAIL |
| **FX-SHARED-2** | Two devices behind one shared link (SHARED classes) | RES, AVAIL, ISO |
| **FX-MULTI** | Two instances of one manifest key, each with a device using the same protocol-native address | INST, DISC |
| **FX-HUB** | An in-process Hub (`AppContext` + server) with persistence, as the existing gateway e2e tests build | Platform CTs |
| **FX-PREV-DATA** | Persisted data fixtures (instance config, bindings, provider records) captured from the previous released format | CFG, VER |
| **FX-SECRETS** | Sentinel values injected into every `secret` field and every credential-bearing exchange | SEC |
| **FX-AUTHZ** | Every driver-related route × every `UserType` role × server-side Developer Mode on/off | SEC |

## 4. Conformance tests

### 4.1 Framework integrity

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-META-01 | DRV-VAL-02 | Static · PLAT | Enumerate every class implementing `INativeProtocolDriver` under `services/protocols/src`; compare with FX-HARNESS registrations | Every class has a harness registration declaring its applicability tags; zero unregistered classes |
| CT-META-02 | DRV-GOV-01 | Static · PLAT | Parse the master register, this specification and the deviation register | Every register ID maps to ≥ 1 existing CT or MV; every CT/MV cites ≥ 1 existing requirement; every requirement with status "Not met" lists ≥ 1 DEV; every DEV exists; every expected-failure entry names an Open DEV; no ID is duplicated |

### 4.2 Architecture

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-ARCH-01 | DRV-ARCH-03 | Static · ALL | Map each driver class (CT-META-01 list) to `FIRST_PARTY_MANIFESTS` by protocol | Every class maps to exactly one manifest key |
| CT-ARCH-02 | DRV-ARCH-02 | Static · PLAT | Compare the member list of `INativeProtocolDriver` and `IBackendAdapter` with a committed allowlist; each allowlist change must cite an ADR | No member outside the allowlist; every allowlist entry added after the baseline cites an ADR number |

### 4.3 Resources and cleanup (RG-2)

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-RES-01 | DRV-RES-01 | Per class · ALL | Bind a device; `unbind` it twice; `unbind` an unknown device ID | RG-2 (a) |
| CT-RES-02 | DRV-RES-01 | Per class · ALL | Bind every supported capability; `unbind`; query immediately | RG-2 (b) |
| CT-RES-03 | DRV-RES-02, DRV-ISO-02 | Per class · SHARED, with FX-SHARED-2 | Unbind device A; command and update device B; unbind B | RG-2 (c); FX-HANDLES shows the shared resource released only after B |
| CT-RES-04 | DRV-RES-05 | Per class · ALL | Bind, unbind, bind again on the same driver object | RG-2 (d): the second bind passes CT-STATE-03 and CT-CMD-04 exactly as a fresh bind |
| CT-RES-05 | DRV-RES-03, DRV-RES-06 | Per class · ALL, with FX-HANDLES | Bind two devices; `disconnect()` | RG-2 (e) |
| CT-RES-06 | DRV-RES-04 | Per class · ALL | Subscribe two `onState` listeners; unsubscribe one; trigger a report | RG-2 (f); the remaining listener receives the report |
| CT-RES-07 | DRV-RES-06 | Per class · ALL, with FX-HANDLES | 100 bind/unbind cycles and 20 connect/disconnect cycles (Validation standard layer 9) | Open handles attributable to the driver return to the pre-test baseline count; heap growth after a forced GC < 10% of the post-warm-up value |

Existing partial coverage: `unbind` tests in 8 driver test files and `services/gateway/src/driver-lifecycle-unbind.e2e.test.ts`; rebind in `native-adapter.test.ts` and `yamaha-driver.test.ts`.

### 4.4 Lifecycle and readiness

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-LIFE-01 | DRV-LIFE-01 | Per class · ALL | With FX-LINK up but FX-DEVICE `silent` and no post-connect read completed, query readiness; then complete synchronization | Device not operational while any master §5.2 condition is false; operational only after all hold; each condition is individually observable |
| CT-LIFE-02 | DRV-LIFE-02 | Platform · PLAT | Register three drivers; make the second refuse connection | The first and third connect and accept commands; the failure is reported for the second only |
| CT-LIFE-03 | DRV-LIFE-03 | Platform · PLAT | Install a driver whose stack throws on start; configure with an invalid value; disable; enable | Each call either returns success with runtime state matching the persisted record, or returns a non-2xx `ApiError` naming the instance; install with a failing start returns non-2xx (or a body whose status is `error`), never `active` |
| CT-LIFE-04 | DRV-LIFE-04 | Platform · PLAT | Commission a device; disable its instance; read devices, bindings, config and availability; re-enable | While disabled: device, bindings and config unchanged, `Device.status` = `unavailable`, FX-HANDLES shows the stack released. After enable: the device passes CT-CMD-04 with no re-commissioning |
| CT-LIFE-05 | DRV-LIFE-05 | Platform · PLAT | Commission two devices on an instance; reference one from a scene and an automation; uninstall | Zero rows remain referencing the instance or its devices in devices, protocol bindings, provider records, pending devices and driver config/secrets; the response lists the scene and automation references |
| CT-LIFE-06 | DRV-LIFE-06 | Platform · ALL | Persist bindings for two devices, one with an address the device no longer answers; restart the Hub | The good device is rebound before its instance reports `ready`; the failed binding is reported for that device by ID; no binding is silently absent |

### 4.5 Availability, health and isolation (RG-5)

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-AVAIL-01 | DRV-AVAIL-01, DRV-AVAIL-02 | Per class · PERSIST, POLL; FX-HUB | Bind; reach `online`; FX-LINK `drop` and, separately, `half-open` | RG-5 (a), measured with FX-CLOCK against the master §5.4 bound for the class's transport type |
| CT-AVAIL-02 | DRV-AVAIL-02, DRV-STATE-07 | Per class · PERSIST, POLL | After CT-AVAIL-01, `restore` with FX-DEVICE first `silent`, then `reporting` | RG-5 (b): no `online` while silent after reconnect; `online` only after an observed resync |
| CT-AVAIL-03 | DRV-AVAIL-03, DRV-ISO-02 | Per class · SHARED, FX-SHARED-2 | Fault device A only; then fault the shared link | RG-5 (c): A only changes in the first case; both change in the second |
| CT-AVAIL-04 | DRV-AVAIL-04 | Platform · PLAT | Drive each combination of lifecycle, binding and connectivity values (master §5.5) | `Device.status` equals the master §5.5 derivation table for every combination; after a Hub restart connectivity is `unknown` for every device; no component other than the owner writes `Device.status` (static check of writers) |
| CT-AVAIL-05 | DRV-AVAIL-05 | Platform + static · PLAT | For each consumer (web and mobile tiles, scene runs, automations, Google voice, Matter bridge), present a device with `unavailable` | Every consumer shows or reports it as not online; static check: no consumer derives availability from a comparison other than with the derived value |
| CT-AVAIL-06 | DRV-AVAIL-01 | Platform · PLAT | Change availability via CT-AVAIL-01 | RG-5 (e): the change appears in the device API response and as a stream frame within 1 s of the derived change |
| CT-HEALTH-01 | DRV-HEALTH-01 | Platform · PLAT | Feed the health verdict each critical condition alone with all others healthy | RG-5 (d): verdict is `error` in every case |
| CT-HEALTH-02 | DRV-HEALTH-02 | Per class · FEEDBACK | Report a value; read diagnostics | Each capability's last-observed timestamp equals the receive time of the report ± 1 s; absent (`null`) before any report |
| CT-ISO-01 | DRV-ISO-01 | Platform · PLAT | Register a driver whose `discover`, `command`, `getState` and `refresh` never resolve, alongside a healthy driver | Each call into the hung driver ends (error or `timed_out`) within its configured timeout; discovery and commands for the healthy driver complete with no added delay beyond 100 ms |
| CT-ISO-02 | DRV-ISO-02 | Per class · SHARED, FX-SHARED-2 | Make device A return malformed frames and time out; command device B 20 times | Every B command reaches its normal outcome; B's p95 dispatch latency changes by < 20% versus a run with A healthy |

### 4.6 State (RG-1)

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-STATE-01 | DRV-STATE-01 | Per class · ALL | Run CT-STATE-02, -03 and CT-CMD-01 to -04; collect every emitted event | RG-1 (a) |
| CT-STATE-02 | DRV-STATE-02, DRV-STATE-05 | Per class · ALL; FX-DEVICE `silent` and `ack-only`; for bus protocols, another writer on the command address | Send one command per supported capability and action | RG-1 (b), including in `ack-only` mode and for writes by another bus participant to the command address |
| CT-STATE-03 | DRV-STATE-02, DRV-STATE-05 | Per class · FEEDBACK; FX-DEVICE `reporting` | Device reports a value, both unsolicited and after a command | RG-1 (c) |
| CT-STATE-04 | DRV-STATE-04 | Per class + static · ALL | Device reports every field it supports and omits the others; static scan for definite literals in state mappers | RG-1 (d): every unsupported field is `null`/absent; the static list in State standard §4.3 has no unjustified entry |
| CT-STATE-05 | DRV-STATE-06 | Per class · NOFEEDBACK | Configure a control with `feedback: "none"`; command it | Capability config reports `feedback: "none"`; zero `observed` events for it; outcome per CT-CMD-03 |
| CT-STATE-06 | DRV-STATE-07 | Per class · READ | Reach `observed` value X; drop the link; change the device to Y; restore | No event re-emits X as new after restore; Y is emitted as `observed` before the device reports synchronized |
| CT-STATE-07 | DRV-STATE-03 | Platform · PLAT | Inject events with each provenance value at the Hub | RG-1 (e): only `observed` reaches persistence, automations, voice, HomeKit/Matter bridge, analytics, keypad feedback, scene-run confirmation and the native adapter cache |

Existing partial coverage: `services/gateway/src/knx-state-provenance.e2e.test.ts` (KNX only).

### 4.7 Commands

Outcome semantics are defined in the [State and Command standard §7.2](./Driver-State-and-Command-Standard.md#72-outcomes-drv-cmd-01-target).

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-CMD-01 | DRV-CMD-01, DRV-CMD-07 | Per class + platform · ALL | Cause each pre-send failure after a command ID exists: unsupported capability, device `unavailable`, `refuse-connect`, queue expiry, supersession before send. (Schema-invalid and unauthorized requests get no command ID; they are covered by CT-CMD-09 and CT-SEC-02.) | Outcome `not_sent` with the matching reason; FX-FRAMES shows zero state-changing frames sent for that command |
| CT-CMD-02 | DRV-CMD-01 | Per class · ALL whose protocol has an explicit negative response; FX-DEVICE `refusing` | Command each capability | Outcome `rejected` with reason `device_refused`; never `not_sent`, never `confirmed` |
| CT-CMD-03 | DRV-CMD-01, DRV-CMD-06, DRV-CMD-07, DRV-STATE-06 | Per class · ALL; FX-DEVICE `ack-only` and `silent`; FX-LINK `drop` after the first byte of the write; FX-CLOCK | Command and advance past the deadline | Outcome `indeterminate` in every case, with `ack` = `received` in `ack-only` mode; never `confirmed`; never `not_sent` once any byte left (connection-loss case) |
| CT-CMD-04 | DRV-CMD-01, DRV-CMD-06 | Per class · FEEDBACK; FX-DEVICE `reporting` | Command; device reports the target value before the deadline | Outcome `confirmed`, and the confirming event is the `observed` report (not the ACK); `resolvedAt` ≤ `deadlineAt` |
| CT-CMD-05 | DRV-CMD-08 | Platform · PLAT; FX-CLOCK | Let a command become `indeterminate`; then deliver a matching `observed` report | Device state updates to the report; the outcome stays `indeterminate`; no second outcome record |
| CT-CMD-06 | DRV-CMD-02, DRV-DIAG-06 | Platform · PLAT | Issue a command through the route | The response carries a command ID and deadline; the same ID appears on the dispatch, driver trace and outcome records |
| CT-CMD-07 | DRV-CMD-03 | Per class · ALL; FX-LINK `drop`; FX-DEVICE `silent` | For each relative, toggle, momentary and movement command (classes per evidence record): fail the first write; also issue a toggle when the cache holds only a commanded value | FX-FRAMES shows exactly one attempt per non-idempotent command; nothing is queued for replay; the toggle is protocol-native or rejected as `not_sent`, never computed from a non-observed value |
| CT-CMD-08 | DRV-CMD-04 | Per class · QUEUE; FX-CLOCK | Queue one command of each class while disconnected; advance time past the capability deadline; reconnect | No queued command is sent after its deadline; expired ones end `not_sent` (reason `expired`); a newer absolute command supersedes an older unsent one |
| CT-CMD-09 | DRV-CMD-05 | Per class + platform · ALL | Send a schema-invalid command at the route; send a valid but unsupported command to the driver | Route: 422 `validation_failed` before any driver call. Driver: throws, never resolves silently; outcome `not_sent` (reason `unsupported_capability`) |
| CT-CMD-10 | DRV-CMD-09 | Per class · READ | Produce `indeterminate` via `ack-only`; device then answers reads | The driver issues a read of the affected capability within the evidence-record retry window; the result arrives as `observed`; the outcome stays `indeterminate` (CT-CMD-05) |

### 4.8 Discovery

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-DISC-01 | DRV-DISC-01 | Per class · DISC; FX-MULTI for MULTI | Scan three times; restart the Hub; scan; uninstall a sibling instance; scan | The same physical device has the same (instance identity, protocol-native ID) in every scan; two physical devices never share one |
| CT-DISC-02 | DRV-DISC-02 | Platform · DISC, FX-MULTI | Commission unit N on instance 1; scan | Instance 1's unit N is not listed as new; instance 2's unit N is listed as new |
| CT-DISC-03 | DRV-DISC-03 | Per class · DISC, FX-FRAMES | Run `discover()` | Zero state-changing frames; zero bindings created |
| CT-DISC-04 | DRV-DISC-04 | Per class · DISC | For each discovered device, bind every offered capability and command or read it | Every offered capability produces a non-`not_sent` outcome or an `observed` read; no offered capability returns "unsupported" |
| CT-DISC-05 | DRV-DISC-05, DRV-ISO-01 | Platform · PLAT | Run discovery with one healthy, one failing and one hung driver | Results: `complete`, `failed` (with error), `timed_out`; the hung driver's results are absent or flagged partial; total time ≤ the per-driver timeout + 1 s |

### 4.9 Multiple instances

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-INST-01 | DRV-INST-01 | Platform · MULTI, FX-MULTI | Install instances A then B; record B's runtime identity; uninstall A | B's runtime identity is unchanged; B's devices pass CT-CMD-04 with no re-registration |
| CT-INST-02 | DRV-INST-02 | Platform · MULTI, FX-MULTI | Reconfigure, fail (`drop`), disable and uninstall A in turn | B's configuration, credentials, bindings, cached state, availability and command outcomes are unchanged throughout |
| CT-INST-03 | DRV-INST-03 | Platform · MULTI, FX-MULTI | Commission unit N on both instances; command each | Two distinct devices; each command reaches only its own instance (FX-FRAMES) |

### 4.10 Configuration and versioning

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-CFG-01 | DRV-CFG-01 | Static · ALL | Parse every manifest with the `DriverManifest` schema | All parse |
| CT-CFG-02 | DRV-CFG-02 | Platform · CFG | Submit invalid values for each field type | Rejected with a field-level `validation_failed`; nothing stored |
| CT-CFG-03 | DRV-CFG-03, DRV-VER-01 | Platform · CFG, FX-PREV-DATA | Load previous-version instance config; start the current version | Every previous field is migrated or reported; zero fields silently dropped; migration recorded with a version |
| CT-CFG-04 | DRV-CFG-04 | Platform · PLAT | Install, update and roll back a manifest whose `hubMinVersion` exceeds the running Hub | All three refused with an error naming both versions |
| CT-CFG-05 | DRV-CFG-05 | Platform · PLAT | Back up a Hub with configured instances and bindings; restore to an empty Hub | Instance config (secrets decryptable), bindings and provider records equal the originals field by field |
| CT-CFG-06 | DRV-CFG-06 | Platform · PLAT, FX-PREV-DATA | Roll back to a version whose schema lacks a current field | Either the older version starts with compatible config, or the rollback is refused before any change |
| CT-CFG-07 | DRV-CFG-07 | Platform · CFG | Define one key at fleet, instance and binding scope in every combination | The effective value always comes from the highest defined scope; diagnostics name the source scope for each key; secret values never appear |
| CT-CFG-08 | DRV-CFG-08 | Platform · CFG | Apply a fleet default; save instance config; change the fleet default | The persisted instance config never contains the fallback; the new fallback takes effect with no instance write |
| CT-CFG-09 | DRV-CFG-09 | Platform · ALL | Bind with an unknown key and with out-of-range values in binding config | Rejected with a field-level `validation_failed` before the driver binds; nothing persisted |
| CT-VER-01 | DRV-VER-01, DRV-VER-02 | Platform · PLAT, FX-PREV-DATA | Start the current version on previous-format bindings and provider records, including an address whose format changed | Each record is migrated or refused with a per-device error; no binding attaches to a device other than the one it addressed before |
| CT-VER-02 | DRV-VER-04, DRV-ARCH-04 | Static + platform · PLAT | Compare manifest version, driver-reported version and the displayed installed version; call `update()`/`rollback()` | RG-4 (e); the displayed version equals the running code's version before and after every call |
| CT-VER-03 | DRV-VER-03 | Platform · PLAT, FX-PREV-DATA | Roll back to a version that cannot read the current persisted format | Refused with a clear error; zero persisted records changed |

Existing partial coverage: `services/drivers/src/manifests.test.ts`; `services/drivers/src/config.test.ts` (validation; fallbacks at lines 88–135).

### 4.11 Security and diagnostics

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-SEC-01 | DRV-SEC-01 | Platform · SECRET | Store secret fields; read them back through every API | Ciphertext at rest; every response masks the value |
| CT-SEC-02 | DRV-SEC-03 | Platform · PLAT, FX-AUTHZ | Call every route in the matrix | RG-3 (a)(b) |
| CT-SEC-03 | DRV-SEC-04 | Per class · RAW | Send tokens containing CR, LF, NUL and each other C0 control character | RG-3 (c); FX-FRAMES shows nothing written |
| CT-SEC-04 | DRV-SEC-05 | Per class · ALL | Feed each parser ≥ 10,000 generated inputs (Validation standard layer 10), plus truncated and oversized frames | No uncaught exception; buffers never exceed their declared maximum; resident memory growth < 10% |
| CT-SEC-05 | DRV-DIAG-03, DRV-SEC-01 | Per class + platform · SECRET, FX-SECRETS | Exercise connect, auth, command, trace and diagnostic export | RG-3 (d); zero sentinel occurrences in logs, traces, exports, diagnostic responses and support bundles |
| CT-SEC-06 | DRV-SEC-07 | Static · PLAT | Inspect the CI security job configuration | `pnpm audit` and Trivy fail the job on High/Critical findings not in a reviewed, unexpired allowlist |
| CT-SEC-07 | DRV-SEC-08, DRV-REL-03 | Static · PLAT | Inspect `DriverChannel`, manifests and client code | RG-4 (d); the enum has exactly `official`; no client references another channel |
| CT-SEC-08 | DRV-SEC-06 | Static · ALL | Scan driver sources for direct physical LAN socket creation outside `supreme-lan` | Zero occurrences outside an allowlist that cites ADR 0022 |
| CT-DIAG-01 | DRV-DIAG-02 | Per class · ALL | Generate 10× each buffer's declared capacity of events | Each buffer's length never exceeds its declared capacity |
| CT-DIAG-02 | DRV-DIAG-04 | Per class + platform · ALL | Cause each error category (transport, authentication, protocol, unsupported, validation, timeout, device-reported) | Each reaches the client as a typed code per [ADR 0025](../architecture/adr/0025-command-outcome-and-error-contract.md) once accepted; none as `internal` |
| CT-DIAG-03 | DRV-DIAG-05 | Static · PLAT | Scan production sources for `console.log` and info-level logging of state payloads | Zero occurrences |

### 4.12 Release, evidence and simulator

| CT | Requirements | Scope · applies to | Procedure | Pass criteria |
|---|---|---|---|---|
| CT-REL-01 | DRV-REL-01 | Platform · PLAT | Run the installer on a signed artifact, an unsigned one and one with a mismatching checksum | RG-4 (a)(b) |
| CT-REL-02 | DRV-REL-02 | Static + platform · PLAT | Build in production mode; list the Driver Manager's trusted keys | RG-4 (c): no key generated at boot is trusted |
| CT-REL-03 | DRV-REL-04 | Static · PLAT | Search docs, manifests and UI strings for "certified" applied to a driver | RG-4 (f): every occurrence has a certification record at the Validation standard §7 location |
| CT-REL-04 | DRV-REL-05 | Static · PLAT | Inspect the release record of a release candidate | Each of RG-1 to RG-5 is "passed" with result links or "failed with exemption" referencing a DEV with disposition Exempted |
| CT-EVID-01 | DRV-EVID-01 | Static · ALL | Map every manifest key and manifest-less protocol to `evidence/<key>.md` | Every record exists and contains every Evidence standard §3 heading, each filled or "Not applicable — reason" |
| CT-VAL-01 | DRV-VAL-04 | Platform · KNX | Run the KNX simulator's self-conformance suite with the unmodified production KNX driver | Every Validation standard §5 capability (items 1–7) has a passing test |

## 5. Manual verification entries

| MV | Requirements | Why it is not automated now | Procedure and evidence | Path to automation |
|---|---|---|---|---|
| MV-01 | DRV-ARCH-01 | "Nothing above the SIL speaks protocol" has no reliable static signal (the gateway legitimately constructs drivers) | Reviewer checks each change outside `services/protocols` for protocol-specific logic; result in the PR review | An import-boundary lint once a driver-construction seam isolates constructors |
| MV-02 | DRV-ARCH-05 | Requires judging whether an interface change has an adequate ADR and migration plan | Reviewer confirms ADR number and migration coverage of implementations and test fakes | Partially by CT-ARCH-02 (allowlist change must cite an ADR) |
| MV-03 | DRV-STATE-08 | A sequencing rule over future changes, not a property of one revision | Reviewer of the change that flips the default confirms DRV-STATE-01 is class 1 and CT-STATE-01 passes for every class | A CI check that fails if the default changes while any class is in the CT-STATE-01 expected-failure list |
| MV-04 | DRV-DIAG-01 | "Genuine value vs placeholder" is not mechanically decidable | Reviewer checks each diagnostic field's source per driver | Per-field provenance on diagnostics snapshots |
| MV-05 | DRV-VAL-01 | Layer coverage per module needs judgement | Reviewer maps test files to layers 1, 2, 4 per driver; recorded in the evidence record §14 | Coverage tags in test names |
| MV-06 | DRV-VAL-03 | Claims appear in free text (docs, release notes, UI) | Reviewer checks every validation-level or "tested on hardware" claim cites evidence of matching class | A doc lint for level terms without an evidence link (partial) |
| MV-07 | DRV-EVID-02 | Evidence tags on prose claims need judgement | Reviewer checks every claim in a changed evidence record carries one tag | A lint for table rows without a tag (partial) |
| MV-08 | DRV-SEC-02 | Depends on vendor authorization models and deployment pipelines outside the code | Reviewer inventories credentials per driver and confirms none spans sites; vendor model recorded with evidence class | A CI check that fails if a deployment workflow renders one credential to more than one Hub |
| MV-09 | DRV-INST-04 | True by construction (one compiled release); nothing to test until independent packages exist | Release reviewer confirms drivers ship only in the release artifact | Becomes a CT if independent driver packages are ever introduced (DEC-007) |

## 6. Expected failures

At the baseline every CT fails or does not exist. When the suite is introduced, each failing (CT, driver
class) pair is listed in an expected-failure list kept in the suite, and each entry names an **Open** DEV
ID. A pair with no DEV is a new deviation and is added to the deviation register in the same change. An
entry is removed only by the fix, never by skipping or deleting the test (Validation standard §1).

## 7. Requirement → verification index

Generated from the master register (§3, "Verification" column), which is authoritative. CT-META-02
checks that this specification defines every referenced ID.
