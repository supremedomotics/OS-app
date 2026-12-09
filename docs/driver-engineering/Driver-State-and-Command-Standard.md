# Driver State and Command Standard

> **Authority:** supporting standard under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) (§0). Governs requirements
> DRV-STATE-01 to -08 and DRV-CMD-01 to -09. Their status and enforcement class live **only** in the
> master's register (§3.5); this document specifies their content. The wire contract for command
> outcomes and errors is proposed in [ADR 0025](../architecture/adr/0025-command-outcome-and-error-contract.md)
> (Proposed, DEC-008).
>
> State correctness and command reliability are one standard because a command is confirmed only by
> observed state. Specifying them separately invites contradictions.
>
> The rules in §2 and §3 were first established, for KNX, in
> [`../design/phase-3.5-physical-validation-gate.md`](../design/phase-3.5-physical-validation-gate.md).
> That document remains the historical record of how they were found and tested. This standard is now
> the normative source.

---

## 1. Principle

A value is the device's state only if the device said it. Writing to the network, and a peer
acknowledging the write, are not evidence that anything physical changed.

## 2. Provenance semantics

`StateProvenance` (`packages/domain-model/src/capabilities.ts`) — `observed | commanded | assumed | unknown`.

| Value | Meaning | May be persisted as device state | May confirm a command | May feed automations, voice, HomeKit/Matter bridge, analytics, keypad feedback, scene-run steps |
|---|---|---|---|---|
| `observed` | Attributable to the device's own report: a declared status or feedback object, a read or poll of the device, a device-initiated event | Yes | Yes | Yes |
| `commanded` | The value a command asked for | No | **Never** | No |
| `assumed` | Inferred from a successful transmit, for a control that declares no feedback | No | **Never** | No |
| `unknown` | The driver cannot say (link down, field not provided, ambiguous source) | No | Never | No |

**Device-reported versus gateway-reported.** A value reported by an intermediate gateway (a bus
interface, a cloud bridge, a hub of another vendor) is `observed` only when that gateway relays a report
the device itself produced. A gateway's cached or optimistic value is `assumed` unless the evidence
record shows the gateway reads it back from the device. Which case applies is recorded per protocol in the
driver's evidence record (§ State feedback), with its evidence class.

## 3. Driver obligations

1. **Declare provenance on every event** (DRV-STATE-01). An event without provenance is a defect, even
   though the Hub currently tolerates it (§5).
2. **Never emit a commanded value as observed** (DRV-STATE-02). If a driver wants to announce what it
   asked for, it emits `provenance: "commanded"`. It never writes a commanded value into the cache that
   `getState()` answers from.
3. **Observe only declared feedback** (DRV-STATE-05). On a shared bus a value on the command address
   may come from another writer. It is not feedback unless the installer or the evidence record
   explicitly declares it so. A status address equal to the command address is ambiguous, and is not
   feedback unless explicitly declared.
4. **Declare absent feedback** (DRV-STATE-06). A control with no feedback path reports
   `capabilities[c].config.feedback = "none"`. The driver emits no `observed` state for it, and its
   command outcome is `indeterminate` with reason `no_feedback_declared` (§7.2).
5. **Resynchronize after reconnect** (DRV-STATE-07). After a transport is re-established, the driver
   reads current state wherever the protocol allows, **before** marking the device synchronized (master
   §5.2). Cached values from before the outage are never re-emitted as new observations.
6. **Do not derive a relative command's result from a non-observed value.** A toggle, or a relative
   step computed from a cached value, may only use an `observed` cached value. With none, the driver
   either sends a protocol-native toggle or step, or rejects the command (DRV-CMD-03).

## 4. State values

### 4.1 Timestamps and freshness

- The `ts` field of `BackendStateEvent` (`services/integration-layer/src/adapter.ts`) must be the time the
  driver received the report, not the time it was relayed. Today the field is documented only as
  "Backend event timestamp"; per-driver compliance is unverified.
- Every capability's last `observed` timestamp must be available to diagnostics (DRV-HEALTH-02).
- A driver's evidence record declares the **freshness bound** for each feedback path: for example "poll
  every 4 s", or "event-driven with a 60 s heartbeat". State older than its bound is **stale**. Stale
  state stays the last known value, but it must not confirm a new command, and it counts as feedback
  absent for readiness (master §5.2).

### 4.2 Persistence

Only `observed` state is persisted (DRV-STATE-03). After a Hub restart, persisted state is the last
known value. It is not current state until the driver resynchronizes (§3.5).

### 4.3 Unknown is never a definite value (DRV-STATE-04)

`PositionState.moving` is `boolean | null`, where `null` means unknown. A driver emits `true` or `false`
only when the protocol carries a motion signal. Sites emitting a definite value without such a signal at
the baseline `dd71f64` (DEV-004; each is a violation until justified by evidence in that driver's record):

| Site | Value |
|---|---|
| `services/protocols/src/matter-codec.ts:166` | `moving: false` |
| `services/protocols/src/zigbee-codec.ts:144` | `moving: false` |
| `services/protocols/src/tuya-driver.ts:193` | `moving: false` |
| `services/protocols/src/shelly-codec.ts:68` | `moving: false` |
| `services/protocols/src/lutron-codec.ts:67` | `moving: false` |
| `services/protocols/src/casambi/entity-mapper.ts:200` | `moving: false` |
| `services/integration-layer/src/apply.ts:50` | `moving: false` (test / simulation model) |
| `services/home/src/home-service.ts:365` | `moving: false` (seed state) |

The same rule applies to every other field. An absent field means unknown, never the schema default.

### 4.4 Devices with no physical feedback

The UI shows the last observed value (if any) and the command outcome `indeterminate` with reason
`no_feedback_declared` (§7.2), presented to the user as "sent — the device cannot report its state". It
never shows a commanded value as the current state.

## 5. Legacy default migration (DRV-STATE-08; DEC-011, Proposed)

Today a missing `provenance` is treated as `observed` at `adapter.ts` (doc), `context.ts:984`,
`native-adapter.ts:99`, `stream.ts:71` and the wire schema `packages/supreme-contracts/src/events.ts:59`.
The migration runs strictly in this order:

1. **Declare.** Each driver declares provenance on every emit site. **Modbus and DALI first**: they are
   known to emit commanded values as state. Each driver's change ships with a regression test.
2. **Conform.** The conformance suite (DRV-VAL-02) checks RG-1 (a)–(c) for every driver class.
3. **Require.** `provenance` becomes a required field on the driver-emitted event type (an interface
   change under master §0.3).
4. **Flip.** Only then does the Hub's default for a missing value change from `observed` to `unknown`.

**Never flip first.** If the default changed while drivers were still undeclared, every undeclared
driver's state would stop being persisted and stop feeding consumers, freezing state across every
installed home.

## 6. Consumers and their gates

| Consumer | Gate | Status |
|---|---|---|
| Hub persistence and fan-out to automations, voice, HomeKit, analytics, keypad feedback | `context.ts` `onBackendState` (`:984`) | Implemented |
| Scene-run step confirmation | `context.ts:1134` | Implemented |
| Matter bridge (Apple Home) state feed | `context.ts:1220` | Implemented |
| Native adapter `getState()` cache | `native-adapter.ts:99` | Implemented |
| Client stream | `stream.ts:71` forwards the label; Dart `ResidenceState` ignores non-observed frames | Implemented |
| Dart `CommandTracker` confirmation | only from observed frames | Implemented (Phase 3.5 record) |

Every gate's protection is only as good as DRV-STATE-01/02. A new consumer of driver state must go
through one of these gates and must be added to this table.

---

## 7. Command execution contract

### 7.1 What exists today

- `INativeProtocolDriver.command(): Promise<void>`. A resolved promise means the driver attempted the
  write. It does **not** mean the device acted.
- `POST /v1/devices/:id/command` returns `{ accepted: true, device }` and logs "command sent". It
  carries no command identifier and no deadline (`routes/devices.ts:68-91`).
- The SIL applies no timeout around the driver call (`sil.ts` `command`).
- Confirmation exists only in the Dart client's `CommandTracker` and in Hub scene runs, from observed
  state against per-capability deadlines.

### 7.2 Outcomes (DRV-CMD-01; target)

Every command that receives a command ID (§7.3) ends in exactly **one** of four final outcomes
(DEC-005, Proposed). Until then it is `pending`, which is not an outcome.

| Outcome | Precise meaning | What it guarantees |
|---|---|---|
| `not_sent` | The Hub or driver proves that no state-changing byte for this command left the Hub: unsupported capability, device unavailable, connect refused or failed, queued and expired, superseded before sending, refused by driver-side validation. | The command had **no effect**. Safe to retry. |
| `rejected` | After transmission, the device or its gateway returned an **explicit negative response** to this command (a protocol NAK, an error status from the device). | The device received it and declined. Its state is whatever it next reports. |
| `indeterminate` | The command **may** have been sent, and neither confirmation nor rejection arrived by the deadline. This covers: acknowledgement only, no feedback declared (§3 item 4), no feedback before the deadline, connection lost after any byte was written, superseded after sending, an observed value different from the target, and any driver failure that cannot prove nothing was sent. | **Nothing.** The physical result is unknown and must be presented as unknown. Retry only per §7.4. |
| `confirmed` | An `observed` state event (§2) matching the commanded target, within the capability's tolerance, arrived after dispatch and before the deadline. | The device reported the target state. |

Rules:

1. **When in doubt, `indeterminate`.** `not_sent` requires proof. A driver failure that does not say
   whether bytes left the Hub is `indeterminate`.
2. **Only observation confirms.** A protocol acknowledgement, an HTTP 200 from the device, a successful
   socket write, or the driver's own commanded event never produce `confirmed` (§7.8).
3. **Outcomes are final** (DRV-CMD-08). A later observation updates state, not the outcome.
4. Each outcome carries a **reason code** and an **`ack` attribute** (`received`, `not_received`,
   `not_applicable`). The codes are listed in ADR 0025 §2.

**Withdrawn vocabulary.** An earlier draft of this section defined seven outcomes. Each maps onto the
four as follows:

| Earlier outcome | Now |
|---|---|
| `rejected` (validation, authorization, unsupported — nothing sent) | Validation and authorization failures happen before a command ID exists and are HTTP errors with no outcome. Unsupported capability: `not_sent` / `unsupported_capability`. |
| `sent` | `pending`, then final per this table |
| `acknowledged` | `ack: received`; outcome `indeterminate` / `ack_only` unless observed state confirms it |
| `confirmed` | `confirmed` (unchanged) |
| `sentUnverified` | `indeterminate` / `no_feedback_declared` |
| `failed` | Before sending: `not_sent`. Explicit device refusal: `rejected`. Deadline expired or connection lost after sending: `indeterminate`. |
| `expired` | `not_sent` / `expired` |
| `superseded` | Before sending: `not_sent` / `superseded`. After sending: `indeterminate` / `superseded_after_send`. |

### 7.3 Identity and deadlines (DRV-CMD-02; planned)

Every Hub command gets an identifier at the Hub boundary, carried through diagnostics traces
(DRV-DIAG-06). Deadlines per capability use the values already shared by the Hub and the Dart client
(`services/gateway/src/scene-runs.ts` `DEFAULT_DEADLINES`): `onoff` 10 s, `brightness` 10 s, `media`
10 s, `temperature` 15 s, `position` 90 s; any other capability 10 s. A device that reports
`moving: true` extends its own deadline. `moving: null` never does.

Recommended implementation (no driver interface change): keep `command(): Promise<void>`. The SIL
issues the identifier and deadline and derives the outcome from provenance-labelled events, the
pattern scene runs already prove. Draft ADR 0025 keeps this signature. It adds only a typed error that
a driver throws to say whether anything was sent, because a resolved or rejected promise alone cannot
distinguish `not_sent` from `indeterminate`.

### 7.4 Idempotency classes, retry and queueing (DRV-CMD-03, -04)

| Class | Examples | Automatic retry | Queue while disconnected |
|---|---|---|---|
| Absolute | on, off, set level 40%, set setpoint 21 °C, select input HDMI2 | Allowed, within the deadline, only after a `not_sent` outcome (proof nothing was sent, e.g. connect refused). A missing ACK is not such proof | Not by default (ADR 0025 §7: unreachable devices are refused). Only under separately designed, explicitly requested deferred execution, expiring no later than the deadline, with supersession |
| Relative | volume +2, dim up 10%, step | **Never** | **Never** |
| Toggle | toggle power | **Never** | **Never** |
| Momentary or trigger | doorbell or scene trigger, IR-style key press, "open gate" pulse | **Never** | **Never** |
| Movement start/stop | open, close, stop for shades or gates | Stop: allowed once. Open/close: as absolute only if the protocol command is absolute (target position). Otherwise never. | Stop: never (stale). Others: as their class. |

Each driver's evidence record classifies each of its commands (§ Commands).

*Correction (2026-12-09):* the absolute-class retry rule previously named "no ACK" as an error where
nothing was applied. A missing acknowledgement does not prove the command was not applied, so retrying
on it could repeat an effect; retry now requires a `not_sent` outcome. Queueing absolute commands is no
longer a default (ADR 0025 §7, Proposed).

**Known latent violation:** `OfflineCommandQueue` (`services/protocols/src/knx/offline-command-queue.ts`)
defaults to a 300 s TTL, longer than any deadline, and queues commands of every class. It is used by
`SupremeKnxDriver`, which in production serves **discovery only** (`installer-context.ts:845-850`). It
must conform to this section before that driver carries commands.

### 7.5 Ordering, supersession, cancellation

- Commands for one device and capability are sent in issue order.
- A newer absolute command supersedes an older one not yet sent. The older one's outcome is
  `not_sent` with reason `superseded`. If the older one was already sent, it ends `indeterminate`
  (`superseded_after_send`) unless confirmed first.
- A user stop on a moving device cancels any queued movement command for that device.

### 7.6 Connection loss and partial success

- If the transport drops after any byte was written and before confirmation, the outcome stays
  `pending` until the deadline. If the device reconnects and the resync (§3.5) observes the target
  before the deadline, the outcome is `confirmed`. Otherwise it is `indeterminate` with reason
  `connection_lost_after_send`. It is never assumed, and never `not_sent`.
- A multi-capability or multi-device action (a scene) reports a per-step outcome. Its aggregate is
  `confirmed` only if every step is `confirmed`. A step without feedback (`indeterminate` /
  `no_feedback_declared`) makes the aggregate `indeterminate`; it no longer counts as success. *(This
  changes the earlier rule, which counted `sentUnverified` as success. Proposed with ADR 0025, open
  question 3.)*

### 7.7 What must never happen

- Treating a successful network write as proof of physical state.
- Blind retry of a non-idempotent command.
- Executing a command after the user was told it failed (queue TTL beyond the deadline).
- Reporting `accepted` to the user as "done".
- Reporting `not_sent` when any byte may have left the Hub.
- Changing a final outcome after the fact.

### 7.8 Acknowledgement is not provenance (DEC-004, Proposed)

Two separate questions are answered by two separate mechanisms:

| Question | Answered by | Values |
|---|---|---|
| Is this **state value** a fact about the device? | Provenance on the state event (§2) | `observed`, `commanded`, `assumed`, `unknown` |
| What happened to this **command**? | The command outcome (§7.2) | `not_sent`, `rejected`, `indeterminate`, `confirmed`, with `ack` |

- A protocol acknowledgement is recorded as `ack: received` on the outcome. It never produces an
  `observed` state event and never sets `confirmed`.
- An `observed` event can confirm a command. A `commanded` event never can.
- After an `indeterminate` outcome on a device that supports reads, the driver re-reads the affected
  capability (DRV-CMD-09). The read result is `observed` state. The outcome stays `indeterminate`
  (rule 3 of §7.2), so the user sees the device's real state without the Hub rewriting history.
