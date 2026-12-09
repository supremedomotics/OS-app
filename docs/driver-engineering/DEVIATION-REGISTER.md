# SupremeOS Driver Engineering — Deviation Register

> **Authority:** governance record under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) §0.1. It lists every known place
> where the code **violates** a requirement. Requirement text lives only in the master register; this
> file cites IDs.
>
> **Baseline:** `native-linux` at `dd71f6462a6862d7aba98d197229542543882f69` (master §0.5). All evidence
> below is at that commit unless another commit is named.

---

## 1. What counts as a deviation

| Kind | Example | Recorded here? |
|---|---|---|
| **Violation**: code does the opposite of a requirement | A driver emits a commanded value that the Hub treats as observed | Yes |
| **False claim**: code or documentation states something the code does not do | A version label changes without the code changing | Yes |
| **Latent violation**: violating code exists but is not on a production path today | The KNX offline queue in the discovery-only driver | Yes, disposition *Open (latent)* |
| **Gap**: a required control is simply absent, with no wrong behaviour of its own | No conformance suite yet | **No.** Gaps are the "Planned" / "Not implemented" statuses in the master register |

Every requirement whose status is **Not met** has at least one entry here (DRV-GOV-01). Every entry in
the conformance suite's expected-failure list will name one of these IDs (Conformance specification
§6).

## 2. Dispositions

| Disposition | Meaning |
|---|---|
| **Open** | Known, not fixed, not exempted |
| **Open (latent)** | Known; not on a production path at the baseline; must be fixed before that code is used |
| **Exempted** | Shipped under a written exemption (master §9.7): release record reference, owner and expiry required. None exists. |
| **Remediated** | Fixed by a change **merged into the baseline** and verified by the named CT. Out-of-baseline fixes do not count. |
| **Withdrawn** | Shown not to be a deviation; the evidence is recorded |

**Owner and expiry:** no entry has an assigned owner or an exemption. Both are "unassigned / none"
throughout and are not repeated per row.

## 3. Register

| DEV | Requirement(s) | Gate | Component | Observed at baseline | Evidence @ `dd71f64` | Risk | Disposition | Verified by |
|---|---|---|---|---|---|---|---|---|
| DEV-001 | DRV-STATE-01, DRV-STATE-02 | RG-1 | Modbus driver | Writes a coil, then emits the commanded value through `record()` with no `provenance`; the Hub's legacy default treats it as `observed` | `services/protocols/src/modbus-driver.ts:168-169`, `:217-224` | The Hub persists and fans out a state the device never reported; automations, voice and the Matter bridge act on it | **Open.** Out-of-baseline: commit `6182a4c` ("fix(modbus): enforce state provenance and validate read responses") on `origin/fix/modbus-state-integrity`, plus uncommitted work on that branch. Not merged, not reviewed under this framework | CT-STATE-01, -02, -03 |
| DEV-002 | DRV-STATE-01, DRV-STATE-02 | RG-1 | DALI driver | Emits commanded levels as state with no `provenance` | `services/protocols/src/dali-driver.ts:160-167` | As DEV-001 | Open | CT-STATE-01, -02, -03 |
| DEV-003 | DRV-STATE-01 | RG-1 | 19 further driver classes (all except both KNX classes, Modbus and DALI) | Declare no `provenance`; whether each echoes commanded values is unaudited | [`../drivers.md`](../drivers.md) § Verified driver inventory | Any of them may be producing false observed state | Open (unaudited) | CT-STATE-01, -02 |
| DEV-004 | DRV-STATE-04 | RG-1 | Matter, Zigbee, Tuya, Shelly, Lutron, Casambi codecs; `apply.ts`; home-service seed | Hardcoded `moving: false` with no protocol motion signal | `matter-codec.ts:166`, `zigbee-codec.ts:144`, `tuya-driver.ts:193`, `shelly-codec.ts:68`, `lutron-codec.ts:67`, `casambi/entity-mapper.ts:200`, `integration-layer/src/apply.ts:50`, `home-service.ts:365` | A moving shade reported as stationary; position confirmation logic misled | Open | CT-STATE-04 |
| DEV-005 | DRV-AVAIL-01, DRV-LIFE-04 | RG-5 | `Device.status` | Set to `online` at creation and never updated | `services/home/src/home-service.ts:582`; `packages/domain-model/src/entities.ts:125`; `services/commissioning/src/index.ts:246` | Dead devices shown online; scenes and automations target unreachable devices | Open | CT-AVAIL-01, CT-LIFE-04 |
| DEV-006 | DRV-AVAIL-01, DRV-AVAIL-04 | RG-5 | Provider lifecycle (ADR 0023) | `BOUND` → `ONLINE` immediately when `bind()` returns; no production code writes `OFFLINE` | `services/integration-layer/src/driver-binding-engine.ts:50-51` | A second availability signal that claims liveness without evidence | Open | CT-AVAIL-01, CT-AVAIL-04 |
| DEV-007 | DRV-AVAIL-05 | RG-5 | Google voice integration | Reports `online: device.status !== "offline"`, so `unavailable` is reported as online | `cloud/voice/src/google.ts:83` | Voice assistant tells the user a device is online when the Hub cannot tell | Open | CT-AVAIL-05 |
| DEV-008 | DRV-HEALTH-01 | RG-5 | `computeDriverHealth` | Returns `healthy` (score 94) with `connectionState: "disconnected"` | `services/protocols/src/core/driver-health-engine.ts:56-89` | Masks a critical condition if ever adopted; no production consumer today | Open (latent) | CT-HEALTH-01 |
| DEV-009 | DRV-ISO-01, DRV-DISC-05 | — | SIL discovery and command path | Discovery runs drivers sequentially with no per-driver timeout; `sil.command` applies no timeout | `services/integration-layer/src/native-adapter.ts:303-320`; `services/integration-layer/src/sil.ts:210-219` | One hung driver stalls discovery or a request | Open | CT-ISO-01, CT-DISC-05 |
| DEV-010 | DRV-CMD-01, DRV-CMD-06, DRV-CMD-07, DRV-DIAG-04 | RG-1 | Command route and error mapping | Returns `{ accepted: true }` after the driver call resolves; a plain `Error` from a driver becomes HTTP 500 `internal`; no outcome, no `ack` record, no distinction between "not sent" and "may have been sent" | `services/gateway/src/routes/devices.ts:88-89`; `services/gateway/src/http-errors.ts:25-28` | Clients may present acceptance as success; an uncertain delivery is reported as a server fault | Open | CT-CMD-01 to -04, CT-DIAG-02 |
| DEV-011 | DRV-CMD-03, DRV-CMD-04 | — | KNX `OfflineCommandQueue` | 300 s default TTL against a 10 s `onoff` deadline; queues commands of every idempotency class | `services/protocols/src/knx/offline-command-queue.ts:50`; `services/gateway/src/scene-runs.ts:34` | A command executes long after the user was told it failed; a toggle replays | Open (latent): used only by the discovery-only `SupremeKnxDriver` (`installer-context.ts:845-850`) | CT-CMD-07, CT-CMD-08 |
| DEV-012 | DRV-DIAG-05 | — | Matter bridge feed | `console.log` "TRACE F->G" on every state event | `services/gateway/src/context.ts:1221` | Per-event device data in production logs | Open | CT-DIAG-03 |
| DEV-013 | DRV-SEC-02 | — | Casambi credentials | One Casambi cloud account (API key, email, password) rendered for every Hub, supplied as a fleet configuration default | `.github/workflows/casambi-credentials.yml`; `services/gateway/src/installer-context.ts:2038-2041` | A compromised Hub exposes every site's Casambi account | Open. Vendor authorization model to be verified first (DEC-013) | MV-08 |
| DEV-014 | DRV-SEC-03 | RG-3 | Device diagnostic and raw-command routes | Authorized by `view` / `control` permission only; Developer Mode enforced client-side only | `services/gateway/src/routes/devices.ts:239-345` (raw route `:332-338`) | A user with control permission can inject wire traffic or read traces | Open | CT-SEC-02 |
| DEV-015 | DRV-SEC-04 | RG-3 | AVR `sendRaw` | Writes `${token}\r` with no CR/LF or control-character filtering | `services/protocols/src/avr-driver.ts:447-459` | Command injection on the AVR control link | Open | CT-SEC-03 |
| DEV-016 | DRV-SEC-07 | — | CI security job | `pnpm audit ... \|\| true`; Trivy `exit-code: "0"` | `.github/workflows/ci.yml:98,109` | Known High/Critical vulnerabilities do not block | Open | CT-SEC-06 |
| DEV-017 | DRV-REL-03, DRV-SEC-08 | RG-4 (d) | `DriverChannel` enum, web client | `community`, `certified`, `beta` still modelled | `packages/domain-model/src/drivers.ts:27`; `apps/web-homeowner/src/extensions.tsx` | Implies a third-party channel that must not exist | Open | CT-SEC-07 |
| DEV-018 | DRV-REL-02 | RG-4 (c) | Driver Manager trust | Always trusts a key generated at Hub boot (`"supreme-dev-store"`), in production as well | `services/gateway/src/installer-context.ts:451-458` | Self-signed data presented as release trust | Open | CT-REL-02 |
| DEV-019 | DRV-REL-02 | RG-4 | Driver Store catalog signature | Signs the placeholder payload `first-party:<key>@<version>`; `verifyBundle` is called without a payload, so no content hash is checked | `services/drivers/src/catalog.ts:48`; `services/drivers/src/driver-manager.ts:345` | A signature that proves nothing about code | Open | CT-REL-02 |
| DEV-020 | DRV-VER-04, DRV-CFG-06 | RG-4 | Driver Manager `update()` / `rollback()` | Change only the recorded version of every instance; driver code is unchanged | `services/drivers/src/driver-manager.ts:277-316` | The UI shows a driver version that is not running; a "rollback" restores nothing | Open | CT-VER-02, CT-CFG-06 |
| DEV-021 | DRV-ARCH-04 | RG-4 (e) | Devialet | Manifest `1.0.0` vs `DRIVER_VERSION = "11.0.0-fusion-d11"` | `services/protocols/src/devialet-driver.ts:58` | Two sources of version truth | Open | CT-VER-02 |
| DEV-022 | DRV-ARCH-03 | — | AirPlay, Ajax, Shelly, SIP, Sonos, Tuya, WiiM | Driver classes runnable by boot gating with no manifest | `services/gateway/src/bootstrap.ts:210-263`; `services/drivers/src/manifests.ts` | Drivers outside the manifest, configuration and trust model | Open | CT-ARCH-01 |
| DEV-023 | DRV-ARCH-02 | — | `INativeProtocolDriver` | Protocol-specific members `getAvrInputs`, `setAvrInputCustomName`, `knxFeedbackDiagnostics`, `isSubscribedToGa` on the generic interface | `services/integration-layer/src/protocols/driver.ts:117,124,164,168` | Protocol knowledge leaking into the generic seam | Open. An earlier draft called these "grandfathered"; no exemption is recorded | CT-ARCH-02 |
| DEV-024 | DRV-INST-01, DRV-DISC-01 | — | Multi-instance runtime identity | First instance by install order uses the bare protocol; uninstalling it renumbers a surviving instance onto the bare string | `services/gateway/src/installer-context.ts:2078-2084`, `:3159-3165` | A live instance's identity changes under its devices | Open | CT-INST-01, CT-DISC-01 |
| DEV-025 | DRV-INST-02, DRV-INST-03, DRV-DISC-02 | — | SIL reverse index; commissioning | `backendId` → device index is global; discovery hides another instance's same-numbered unit as "already commissioned" (documented in code as deferred) | `services/integration-layer/src/registry.ts:26,38,80`; `services/commissioning/src/index.ts:184-198` | Second network's devices cannot be commissioned, or could collide | Open | CT-INST-03, CT-DISC-02 |
| DEV-026 | DRV-LIFE-03 | — | `installDriver` | Returns success with `status: "active"` when the runtime stack failed to start; error appears only in the log and later in the registry view | `services/gateway/src/installer-context.ts:3112-3122`, `:1822` | Installer told "installed" for a driver that is not running | Open | CT-LIFE-03 |
| DEV-027 | DRV-VAL-03 | — | `TODO.md` (documentation) | A Completed entry claims `Device.status` "is now reconciled" from driver connectivity; no such code and neither cited file exists at the baseline | `TODO.md:1755` | A false completion claim hides an open RG-5 failure | Open. `TODO.md` is not edited on this branch (held back in Phase 1) | MV-06 |
| DEV-028 | DRV-CMD-03 | — | Modbus driver | `toggle` computes the new value from the cached state, which holds the previously commanded (not observed) value | `services/protocols/src/modbus-driver.ts:161-167` | A toggle after an unconfirmed command can invert the wrong way | Open. Out-of-baseline Modbus work (DEV-001) not reviewed for this | CT-CMD-07 |

## 4. Requirements with status Not met, and their entries

| Requirement | DEV |
|---|---|
| DRV-HEALTH-01 | DEV-008 |
| DRV-CMD-04 | DEV-011 |
| DRV-DIAG-05 | DEV-012 |
| DRV-SEC-02 | DEV-013 |
| DRV-SEC-03 | DEV-014 |
| DRV-SEC-04 | DEV-015 |
| DRV-SEC-07 | DEV-016 |
| DRV-REL-02 | DEV-018, DEV-019 |
| DRV-LIFE-03 | DEV-026 |
| DRV-AVAIL-05 | DEV-007 |
| DRV-DISC-02 | DEV-025 |
| DRV-INST-01 | DEV-024 |
| DRV-INST-03 | DEV-025 |
| DRV-VER-04 | DEV-020 |
