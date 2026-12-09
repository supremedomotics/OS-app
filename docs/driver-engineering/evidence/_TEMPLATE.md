# Protocol Evidence Record — `<driver-key>`

> Template governed by [Driver-Protocol-Evidence-Standard.md](../Driver-Protocol-Evidence-Standard.md).
> Copy this file to `evidence/<driver-key>.md`. Use the manifest key, or the protocol id for a driver
> with no manifest. Fill every section, or write "Not applicable — <reason>". Never delete a section.
>
> **Every claim carries an evidence tag:** `[DOC]` official documentation · `[VENDOR]` vendor-confirmed ·
> `[PHYSICAL]` physically observed (cite the record ID) · `[REVERSE]` reverse-engineered ·
> `[SIM/ASSUMED]` simulated or assumed. `[SIM/ASSUMED]` is never evidence about real hardware.
>
> This record holds **protocol facts**. Generic requirements live in the standards; do not restate
> them here. Reference existing research documents by section; do not copy them.

| Field | Value |
|---|---|
| Driver key / protocol id | |
| Implementing class(es) and file(s) | |
| Manifest key | (or "none" plus reason; see master DRV-ARCH-03) |
| Manifest version / driver-reported version | |
| Record owner | |
| Last reviewed | YYYY-MM-DD |
| Validation level (Validation standard §3) | L0 (unless evidence below earns more) |
| Applicability tags (master §2.5) | e.g. ALL, PERSIST, FEEDBACK, SHARED — each with a one-line reason |

## 1. Supported scope

| Item | Value | Evidence |
|---|---|---|
| Protocol name and version(s) | | |
| Hardware models | | |
| Firmware range(s) | | |
| Interfaces or gateways required | | |
| Cloud dependency | none / optional / required (and why) | |

## 2. Sources

| # | Source (title, version, section, or internal doc path and heading) | Class |
|---|---|---|
| S1 | | |

## 3. Authentication and pairing

Method, credential types, where they are stored (secret fields), pairing flow, failure behaviour,
rotation and revocation.

## 4. Transport and message framing

Transport (TCP / UDP / HTTP / serial / bus interface), ports, framing, encoding, keepalive or heartbeat,
connection limits, whether the link is shared by several devices.

## 5. Discovery and identification

Discovery mechanism, identifiers used for a stable device identity, how duplicates are detected,
discovery timeouts. State what keeps the identity stable across rescans, Hub restarts and sibling
instances (DRV-DISC-01), and confirm that discovery sends no state-changing message (DRV-DISC-03).

## 6. Commands

| Capability command | Wire message | Expected response / ACK | Idempotency class (State standard §7.4) | Retry policy | Evidence |
|---|---|---|---|---|---|
| | | | absolute / relative / toggle / momentary / movement | | |

## 7. State feedback

| Capability | Feedback source (status address, poll, event) | Provenance produced | Freshness bound | No-feedback behaviour | Evidence |
|---|---|---|---|---|---|
| | | observed / commanded / assumed / unknown | | | |

Device-reported versus gateway-reported state (State standard §2): …

Fields the protocol does **not** report (these must be emitted as unknown, never as a definite value): …

## 8. Event subscriptions

What can be subscribed to, how a single subscription is removed, and behaviour on resubscription after
reconnect.

## 9. Timeouts, retries and rate limits

| Operation | Timeout | Retries | Rate limit | Evidence |
|---|---|---|---|---|
| | | | | |

## 10. Error codes and recovery

| Error / condition | Meaning | Driver behaviour | Surfaced as (`SupremeError` code) | Evidence |
|---|---|---|---|---|
| | | | | |

## 11. Availability detection (master §5.4)

| Item | Value | Evidence |
|---|---|---|
| Liveness signal | heartbeat / poll / connection state / none | |
| Detection latency bound | | |
| Recovery condition (resync performed) | | |
| Shared-link fault scope (which devices are affected) | | |

## 12. Security notes

Secrets carried in protocol traffic (which messages must be redacted before tracing), default
credentials, attack surface (listening ports, parsers), protocol library notes (Security standard §9
item 4).

## 13. Known limitations

## 14. Validation status

| Layer / level | Status | Evidence (test files, simulator runs, physical record IDs) |
|---|---|---|
| Layers 1–4 | | |
| Conformance (layer 3) | | |
| Simulator (layer 5) | | |
| Physical records (layer 12) | | |
| Soak (layer 13) | | |
| Certification record | none | |

## 15. Command outcome mapping (State standard §7.2; ADR 0025, Proposed)

| Capability command | Explicit negative response → `rejected` | Acknowledgement (`ack`) | How `confirmed` is observed, and tolerance | Can the driver prove `not_sent`? | Evidence |
|---|---|---|---|---|---|
| | (or "none — protocol has no NAK") | received / not_applicable | (or "cannot be confirmed — `no_feedback_declared`") | yes (when) / no | |

## 16. Multiple instances (master §5.8)

Scope of the protocol-native device ID (per gateway, per bus, global), what an instance shares with its
siblings (none expected; list any exception), and how two instances with the same native address stay
distinct (DRV-INST-01..03).

## 17. Configuration scopes (master §8 item 7)

| Key | Scope (fleet default / instance / binding) | Default | Secret | Validation | Evidence |
|---|---|---|---|---|---|
| | | | yes / no | | |

Binding-configuration schema (DRV-CFG-09): …

## 18. Persisted data and versions (master §8 items 8–9)

Persisted formats this driver depends on (instance config, binding addresses, provider records), their
version, and the migration applied in each driver version (DRV-VER-01..03).

## 19. Conformance results and deviations

| CT / MV | Result (pass / fail / expected failure) | Commit tested | DEV ID if failing |
|---|---|---|---|
| | | | |

Open deviations for this driver ([DEVIATION-REGISTER.md](../DEVIATION-REGISTER.md)): …

## 20. Open questions

## 21. Change log

| Date | Change | Author |
|---|---|---|
| | | |
