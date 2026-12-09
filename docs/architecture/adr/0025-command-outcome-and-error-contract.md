# ADR 0025 — Protocol-neutral command outcome and error contract

- Status: **Proposed** (DEC-008). Not accepted; no code exists for it. Drafted 2026-12-09 during the
  driver-engineering documentation phase; requires owner review before any implementation.
- Date: 2026-12-09
- Evidence baseline: `native-linux` at `dd71f64` (master standard §0.5). Every code citation below was
  read at that commit.
- Governs: DRV-CMD-01, DRV-CMD-02, DRV-CMD-05, DRV-CMD-06, DRV-CMD-07, DRV-CMD-08, DRV-DIAG-04,
  DRV-DIAG-06 ([master standard §3](../../driver-engineering/SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md)).
  Outcome semantics are specified in the
  [State and Command standard §7](../../driver-engineering/Driver-State-and-Command-Standard.md); this
  ADR decides the contract that carries them.

## Context

At the baseline a client cannot tell whether a command had an effect.

1. **The route reports dispatch only.** `POST /v1/devices/:id/command` awaits `sil.command()` and
   returns `{ accepted: true, device }` once the driver call resolves
   (`services/gateway/src/routes/devices.ts:57-96`). The logged message is "command sent"
   (`:79`). `CommandResponse.accepted` is documented as "accepted by the backend (optimistic clients
   reconcile via WSS)" (`packages/supreme-contracts/src/rest.ts:116-120`). No command identifier,
   deadline or final outcome exists. The WSS `CommandAckFrame` has the same `accepted` / `error`
   shape (`packages/supreme-contracts/src/events.ts:65-70`).
2. **Failures have two shapes.** The SIL, the provider router and the native adapter throw
   `SupremeError("backend_unavailable")`, which `sendError` maps to **503**
   (`sil.ts:216`, `provider-router.ts:67,71`, `native-adapter.ts:241,255,265,464`;
   `packages/supreme-contracts/src/errors.ts:37`). A plain `Error` thrown by a driver — the common case
   for wire errors, unsupported actions and disconnection inside a driver — is mapped to **500
   `internal`** with the message hidden (`services/gateway/src/http-errors.ts:25-30`). The client
   therefore cannot distinguish "never sent" from "sent and lost" from "Hub bug".
   *(Correction: an earlier report in this phase said a not-commandable device yields 500. It yields
   503 `backend_unavailable`; only plain driver errors yield 500.)*
3. **The error vocabulary is closed.** `ErrorCode` is a `z.enum` of eight values
   (`errors.ts:8-17`). The TypeScript SDK parses error bodies with `ApiError.safeParse`
   (`packages/supreme-sdk-ts/src/client.ts:859-862`): a code outside the enum fails the parse, and the
   SDK substitutes `internal` with "request failed (&lt;status&gt;)", losing the real code and message.
   It does not crash. A text search of `supreme-mobile-android` at `abcbed6` found no handling of these
   codes; its behaviour with a new code is **unverified**.
4. **Acknowledgement is mistaken for effect.** Several drivers treat a protocol acknowledgement or
   their own write as state (DEV-001, DEV-002, DEV-003, DEV-028). The framework keeps the two concepts
   separate (DEC-004): an acknowledgement shows the message was received, not that the device reached
   the commanded state.

## Decision (proposed)

### 1. Every dispatched command has one outcome record

A command that passes request validation and authorization receives a **command ID** before dispatch.
Its record is:

| Field | Meaning |
|---|---|
| `commandId` | Hub-generated, unique for the Hub's lifetime |
| `deviceId`, `capability`, `action` | What was commanded |
| `issuedAt`, `deadlineAt` | `deadlineAt` from the capability's declared confirmation window (DRV-CMD-06) |
| `outcome` | `pending` until final, then exactly one of `not_sent`, `rejected`, `indeterminate`, `confirmed` |
| `reason` | A reason code from the table below |
| `ack` | `received`, `not_received` or `not_applicable` — whether a protocol acknowledgement arrived. Informational only; never sets `outcome` to `confirmed` |
| `resolvedAt` | When the outcome became final |
| `confirmedBy` | For `confirmed`: a reference to the `observed` state event that confirmed it |

An outcome is **final** once set and never changes (DRV-CMD-08). A later `observed` report updates
device state, never the outcome record.

### 2. Outcomes and reason codes

| Outcome | Precise meaning | Reason codes |
|---|---|---|
| `not_sent` | The Hub or driver proves that no state-changing byte for this command left the Hub. The command had no effect | `unsupported_capability`, `device_unavailable`, `not_connected`, `connect_failed`, `expired`, `superseded`, `driver_refused` (driver-side validation) |
| `rejected` | After transmission, the device or its gateway returned an explicit negative response for this command | `device_refused`, `device_busy`, `invalid_for_device_state` |
| `indeterminate` | The command may have been sent, and neither confirmation nor rejection arrived by `deadlineAt`. The physical result is unknown | `no_feedback_declared`, `ack_only`, `no_feedback_before_deadline`, `connection_lost_after_send`, `superseded_after_send`, `observed_mismatch`, `delivery_unknown` |
| `confirmed` | An `observed` state report matching the commanded target arrived after dispatch and before `deadlineAt` | `observed_match` |

Rules:

- **Default to `indeterminate`.** If the driver cannot prove that nothing was sent, the outcome is
  never `not_sent`. A plain `Error` from a driver is classified `indeterminate` / `delivery_unknown`.
- **An acknowledgement alone yields `indeterminate` / `ack_only`**, with `ack: received`.
- **`observed_mismatch`:** an observed value different from the target is not treated as a rejection,
  because another actor may have changed the device. It is `indeterminate`.
- **Matching is a platform responsibility**, per capability, with a tolerance declared by the capability
  (for example level ± 1). Relative commands (`step`, `toggle`) are confirmed only if the driver declares
  a verifiable target; otherwise they end `indeterminate`.

### 3. Driver contract

Drivers report delivery with a typed error instead of a plain `Error`:

```text
DriverCommandError {
  category: transport | authentication | protocol | unsupported | validation | timeout | device_reported
  delivery: not_sent | maybe_sent | sent_refused
  reason:   one of the reason codes above
  message:  human-readable, secret-free (DRV-DIAG-03)
}
```

`delivery: sent_refused` maps to `rejected`, `maybe_sent` to `indeterminate`, and `not_sent` to
`not_sent`. A driver resolves `command()` once its write completed. The platform then waits for
`observed` feedback until `deadlineAt`.

The method signature `command(): Promise<void>` is **unchanged**, as the State and Command standard
§7.3 recommends. What changes is what a driver throws. A resolved or rejected promise alone cannot
distinguish `not_sent` from `indeterminate`. Exporting the error type is still a shared-contract
addition (`services/integration-layer/src/protocols/driver.ts`) and is subject to DRV-ARCH-05.

### 4. Client contract (REST and WSS)

- `POST /v1/devices/:id/command`
  - Errors before a command ID exists (validation, authorization, unknown device) remain plain HTTP
    errors, as today. They have no outcome record.
  - A synchronous `not_sent` or `rejected` returns a non-2xx `ApiError` with a typed code (below) and
    the additive optional fields `commandId`, `outcome` and `reason`.
  - Otherwise the route returns **202** with
    `{ accepted: true, commandId, deadlineAt, outcome: "pending" | "indeterminate", device }`.
- The final outcome is delivered on the WSS stream as a new `command_outcome` frame, and is readable
  with `GET /v1/commands/:commandId` for the retention period.
- `accepted` is retained for one migration period with an unchanged type. It now means "the Hub
  dispatched it or cannot prove it did not", and is documented as **not** meaning effect.

### 5. Error codes

Additive codes, all proposed:

| Code | HTTP | Used for |
|---|---|---|
| `device_unavailable` | 503 | `not_sent` / `device_unavailable`, `not_connected`, `connect_failed` |
| `capability_unsupported` | 422 | `not_sent` / `unsupported_capability` |
| `device_rejected` | 409 *(open question)* | `rejected` |
| `command_expired` | 409 *(open question)* | `not_sent` / `expired`, `superseded` |

`backend_unavailable` stays for SIL- and adapter-level unavailability. `internal` is reserved for Hub
defects and must not be produced by a classified driver failure (DRV-DIAG-04).

### 6. Migration (no step is implemented)

1. **Client tolerance first.** The SDK must keep the HTTP status, message and raw code when
   `ApiError.safeParse` fails on an unknown code, instead of substituting `internal`. The mobile clients
   must do the same. New codes are not emitted until every supported client version tolerates them.
2. **Additive fields.** Add `commandId`, `deadlineAt`, `outcome` and `reason` as optional fields to
   `CommandResponse`, `ApiError` and `CommandAckFrame`. Add the `command_outcome` frame and the GET
   route. Additive optional fields on `z.object` schemas are stripped, not rejected, by older parsers.
3. **Platform classification.** Introduce the outcome record, matching and deadlines. Plain driver
   errors become `indeterminate` / `delivery_unknown`.
4. **Drivers adopt `DriverCommandError`** one class at a time, tracked by CT-CMD-01..04 expected
   failures (Conformance spec §6).
5. **Emit the new error codes** (step 1 must be complete).
6. **Re-document `accepted`**, and later deprecate it under DRV-ARCH-05.

### 7. Command policy (proposed, owner direction 2026-12-09)

1. **Unreachable devices are refused immediately by default.** A command to a device whose derived
   availability (ADR 0026) is not `online` ends `not_sent` / `device_unavailable` before anything is
   sent. This replaces the router's current treatment of `OFFLINE` as commandable
   (`provider-router.ts:24`) once ADR 0026 is implemented.
2. **No generic deferred-command queue.** The Hub does not hold commands for later delivery. The KNX
   `OfflineCommandQueue` is an existing generic queue in the discovery-only driver and is recorded as
   DEV-011; it must not be extended to live control. DRV-CMD-04 remains as the bound on any queue
   that exists.
3. **The four outcomes keep their precise meanings** (§2). No outcome is added or redefined to
   describe deferral.
4. **A protocol acknowledgement is not confirmation of physical state** (§2 rules; DEC-004).
5. **Any future deferred execution** (for example "run when the device is back") must be explicitly
   requested by the user or automation, cancellable, time-limited, and specified in its own ADR. It is
   not a default and not a transport retry.
6. **Non-idempotent commands are never blindly retried** (relative, toggle, momentary, movement
   start; State standard §7.4). Automatic retry of an absolute command is permitted only after an
   outcome that proves nothing was sent (`not_sent`), and within the deadline.

## Consequences

- Clients gain an honest answer. "Sent and unknown" is no longer reported as success, nor as a Hub
  error.
- Drivers without feedback can never show `confirmed`. Their commands end `indeterminate` /
  `no_feedback_declared` (DRV-STATE-06), and the UI must present that honestly.
- Adding error codes is a breaking change for strict clients; step 1 is a hard prerequisite.
- Outcome records add state to the Hub. Retention and memory bounds fall under DRV-DIAG-02.
- Scenes, automations and voice integrations must consume per-step outcomes.

## Open questions (for the owner)

1. **Unreachable devices.** Proposed answer recorded in §7: refuse immediately; no generic queue.
   Still Proposed with this ADR. Coupled to ADR 0026.
2. HTTP status for `device_rejected` and `command_expired` (409 vs 502 vs 422).
3. **Scene aggregate.** Proposal: report a per-step outcome. The run is `confirmed` only if every step
   is confirmed; `partial` if some step is `not_sent` or `rejected`; otherwise `indeterminate`. The
   current run status (`completed` / `failed` / `partial`, `scene-runs.ts:251`) maps onto this only with
   a defined rule.
4. Outcome retention: in-memory bounded ring vs persisted, and for how long.
5. Whether `pending` is exposed to clients, or only final outcomes.

## Relationship to other decisions

- DEC-004 (provenance ≠ acknowledgement) and DEC-005 (four outcomes): this ADR is their contract.
- ADR 0026 (availability ownership) supplies `device_unavailable`.
- On acceptance, the State and Command standard §7 is normative for semantics and this ADR for the wire
  format.
