# ADR 0026 — One owner for device availability

- Status: **Proposed** (DEC-006). Not accepted; no code exists for it. Implementation and migration
  implications require owner review before acceptance. Drafted 2026-12-09.
- Date: 2026-12-09
- Evidence baseline: `native-linux` at `dd71f64` (master standard §0.5). Every code citation below was
  read at that commit.
- Governs: DRV-AVAIL-01..05, DRV-LIFE-01, DRV-LIFE-04 and master standard §5.5
  ([master standard](../../driver-engineering/SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md)).
- Would amend: ADR 0023 (on acceptance only; ADR 0023 remains in force until then — master §10.4).

## Context

At the baseline, three state vocabularies describe whether a device is usable. None of them is kept
true at runtime.

| Vocabulary | Where | What writes it at the baseline |
|---|---|---|
| `Device.status`: `online` / `offline` / `unavailable`, default `online` | `packages/domain-model/src/entities.ts:106,125` | Set to `"online"` at creation only (`services/commissioning/src/index.ts:246`, `services/home/src/home-service.ts:582`). No code updates it afterwards (DEV-005) |
| `DeviceLifecycleState` (ADR 0023): `DISCOVERED` … `BOUND`, `ONLINE`, `OFFLINE`, `ERROR`, `REMOVED` | `services/integration-layer/src/device-lifecycle.ts`, persisted by `ProviderRegistry` | `DriverBindingEngine.bind()` moves `BOUND` → `ONLINE` immediately after a successful `bind()`, with no reachability check (`driver-binding-engine.ts:50-51`, DEV-006). No production code transitions any device to `OFFLINE` |
| `DriverLifecycleState`: `created` … `ready`, `operational`, `reconnecting` … | `services/integration-layer/src/protocols/lifecycle.ts:37-55`, `DriverLifecycleController` at `:98` | Exported (`services/integration-layer/src/index.ts:60`) but used by no production driver |

Consequences visible at the baseline:

- **Consumers read a value that never changes.** Scene runs skip devices whose status is not `online`
  (`services/gateway/src/scene-runs.ts:107`). The installer report lists "offline devices"
  (`installer-context.ts:2855`). Google voice reports `online: device.status !== "offline"`
  (`cloud/voice/src/google.ts:83`), so `unavailable` is reported **online** (DEV-007). All three see
  `online` for every device forever.
- **Binding is reported as connectivity.** `ONLINE` means "bind succeeded", not "reachable".
  `DriverBindingEngine.health()` reports driver-wide `isConnected()` for every device
  (`driver-binding-engine.ts:86-91`); a single unreachable device on a connected bus looks healthy.
- **The router treats `OFFLINE` as commandable** (`provider-router.ts:24`). Because nothing writes
  `OFFLINE`, this has no effect today; it will once connectivity is tracked.
- **Three concepts share one enum.** `DeviceLifecycleState` mixes binding progress (`BINDING`,
  `BOUND`), connectivity (`ONLINE`, `OFFLINE`) and failure (`ERROR`), so a device cannot be both
  "bound" and "unreachable" without losing one of the two facts.

## Decision (proposed)

### 1. Three separate dimensions

The dimensions, their values and the derivation table are defined in
[master standard §5.5](../../driver-engineering/SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md#55-availability-dimensions-and-ownership-drv-avail-04--05-dec-006-proposed)
and are not restated here. This ADR decides where each one is held and who writes it:

| Dimension (master §5.5) | Held in | Written by |
|---|---|---|
| **Lifecycle** (`registered`, `active`, `disabled`, `removed`) | `ProviderRegistry`, per device | Commissioning, device removal, and the installer's instance enable/disable/uninstall path, which sets every device of the instance (DRV-LIFE-04, DRV-LIFE-05) |
| **Binding** (`unbound`, `binding`, `bound`, `error`), per capability; the device value is the least-progressed required capability | `ProviderRegistry`, per device and capability | `DriverBindingEngine` only, the sole path to a driver's `bind()`/`unbind()` (ADR 0023) |
| **Connectivity** (`reachable`, `unreachable`, `unknown`) and readiness (master §5.2) | `ProviderRegistry`, in memory only | The driver, through the liveness interface (§3) |

Connectivity is **not persisted**. After a Hub restart it is `unknown` for every device until the
driver reports.

### 2. One owner, one derived value

`ProviderRegistry` becomes the **single writer** of availability. It derives `Device.status` from the
three dimensions using the master §5.5 table.

- No other component writes `Device.status`. The commissioning and home-service creation paths set the
  initial value through the owner. The device is therefore `unavailable` until binding, connectivity and
  readiness are established.
- Every change of the derived value is emitted once on the device stream (DRV-AVAIL-01).
- Consumers read the derived value only (DRV-AVAIL-05). They never infer availability from lifecycle,
  binding or health fields.

### 3. Driver liveness interface (shared-contract change)

An **optional** member on `INativeProtocolDriver`:

```text
onAvailability?(listener: (event: {
  deviceId: DeviceId | null      // null = the driver's whole transport
  connectivity: reachable | unreachable
  synchronized?: boolean         // true once a post-connect read completed (DRV-LIFE-01)
  reason?: string                // secret-free
}) => void): Unsubscribe
```

A driver without it falls back to its driver-wide `isConnected()`: every bound device takes the
driver's connectivity, and `synchronized` becomes true on the first `observed` state event for that
device. The fallback is coarse. Per-device liveness (DRV-AVAIL-03) needs the interface.

`DriverLifecycleController` (`protocols/lifecycle.ts`) remains a driver-internal helper. Where a driver
adopts it, its `connected` / `ready` / `reconnecting` states feed `onAvailability`. It is **not** a
second owner.

### 4. Mapping of existing states

| Persisted `DeviceLifecycleState` | Lifecycle and binding | Connectivity at boot |
|---|---|---|
| `DISCOVERED`, `REGISTERED`, `UNBOUND` | Lifecycle `registered`; binding `unbound` | `unknown` |
| `BINDING` | Lifecycle `active`; binding `binding`, then re-run by the restore path (DRV-LIFE-06) | `unknown` |
| `BOUND`, `ONLINE`, `OFFLINE` | Lifecycle `active`; binding `bound` | `unknown` |
| `ERROR` | Lifecycle `active`; binding `error` | `unknown` |
| `REMOVED` | Lifecycle `removed` | — |

Devices of a disabled driver instance take lifecycle `disabled`, whatever their persisted state.

A persisted `ONLINE` carries no reachability information (DEV-006) and is never read as `reachable`.

### 5. Consumers to migrate

| Consumer | Citation | Change |
|---|---|---|
| Scene runs | `services/gateway/src/scene-runs.ts:107` | None to the comparison. It becomes correct once the value is derived |
| Installer report | `services/gateway/src/installer-context.ts:2855` | None to the comparison |
| Google voice | `cloud/voice/src/google.ts:83` | `online: device.status === "online"` (fixes DEV-007) |
| Command router | `services/integration-layer/src/provider-router.ts:24,69` | Open question 1 |
| Driver health | `driver-binding-engine.ts:86-91` | Report per-device connectivity from the owner |
| Web and mobile tiles | client code | Must present `unavailable` distinctly from `offline` |

## Migration (no step is implemented)

1. Add binding and connectivity fields beside the existing `device_provider.state` column, and
   **keep writing the legacy enum** for one release, so a rollback to the previous version reads valid
   values (DRV-VER-03). The legacy value written is `ONLINE` only when derived `online`, `OFFLINE`
   when `offline`, otherwise `BOUND` / `UNBOUND` / `ERROR`.
2. Introduce the derivation and make the owner the only writer of `Device.status`. Recompute every
   device at boot (connectivity `unknown` → `unavailable` until reported).
3. Add the optional liveness interface and the `isConnected()` fallback.
4. Fix the Google voice comparison. Review every remaining consumer with CT-AVAIL-05.
5. Amend ADR 0023: `ONLINE` / `OFFLINE` become legacy values of the binding enum.

## Consequences

- After step 2, devices show `unavailable` after every Hub restart until the driver reports. This is
  correct but **visible**: tiles change from a false "online" to "unavailable" for a few seconds, and
  for some drivers until their first report.
- Scenes will start skipping devices that are actually unreachable. That is the intended behaviour,
  and it will surface latent faults in the field that were previously hidden.
- One writer removes the class of bug where two components disagree about availability.
- The interface change is subject to DRV-ARCH-05 and must cover test fakes.

## Open questions (for the owner)

1. **Commanding an unreachable device.** `COMMANDABLE_STATES` includes `OFFLINE`. Proposal (ADR 0025
   §7): any device not derived `online` is refused immediately with `not_sent` / `device_unavailable`;
   there is no generic deferred-command queue.
2. **Granularity.** Per device (proposed) or per capability — a multi-function device may have one
   unreachable sub-unit.
3. **Where "synchronized" lives.** In the driver (proposed: via the liveness event) or in the platform
   (first `observed` event per capability).
4. **`DriverLifecycleController`:** adopt it as the standard driver helper, or retire it.
5. **Device.status persistence.** Persist the derived value as a cache (proposed: existing readers keep
   working) or compute it on read.
