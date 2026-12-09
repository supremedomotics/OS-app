# Driver Protocol Evidence Standard

> **Authority:** supporting standard under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) (§0). It governs
> DRV-EVID-01 and DRV-EVID-02, and the evidence side of DRV-VAL-03. Status and enforcement class live
> only in the master register.
>
> This standard is generic. Protocol facts belong in per-driver evidence records
> (`evidence/<driver-key>.md`, from [evidence/_TEMPLATE.md](./evidence/_TEMPLATE.md)), never here.

---

## 1. Purpose

Every behaviour a driver relies on must be traceable to evidence, and the strength of that evidence must
be visible. Without this, a guess built into a driver looks identical to a documented fact, and a
simulator run looks identical to a test on real hardware.

## 2. Evidence classes

| Tag | Class | Definition | May support |
|---|---|---|---|
| `[DOC]` | Officially documented | Stated in the protocol specification or the vendor's published integration documentation. Cite document, version and section. | Design; L1/L2 test expectations |
| `[VENDOR]` | Vendor-confirmed | Confirmed in writing by the vendor (support case, engineering contact) for named models or firmware. Cite date and reference. | Design; L1/L2 test expectations |
| `[PHYSICAL]` | Physically observed | Observed by Supreme on real hardware, recorded in a physical validation record (Validation standard §6). Cite record ID, model, firmware and date. | L3/L4 claims for that model and firmware range only |
| `[REVERSE]` | Reverse-engineered | Inferred from captures, third-party implementations or decompiled behaviour without vendor confirmation. Cite capture or source. | Design, with an explicit risk note; never an L3 claim alone |
| `[SIM/ASSUMED]` | Simulated or assumed | Produced by a simulator, fake or virtual device, or assumed without evidence. | Test scaffolding only; **never** a hardware claim |

Rules:

1. Every protocol claim in an evidence record carries exactly one tag, the strongest one it actually has
   (DRV-EVID-02).
2. **`[SIM/ASSUMED]` evidence is never described as physical validation**, in any document, release
   note, UI text or sales material. A simulator built from `[DOC]` sources still produces
   `[SIM/ASSUMED]` evidence about devices.
3. `[PHYSICAL]` evidence applies to the tested model and firmware range only. Extending it to other
   models needs `[DOC]` or `[VENDOR]` support, or new physical records.
4. When evidence conflicts (for example the documentation says one thing and the hardware does another),
   the record lists both, and the driver follows the **observed** behaviour for the tested firmware,
   with a note.

## 3. Required content of an evidence record

An evidence record must cover the areas below. The template provides the structure. An area that does
not apply is marked "Not applicable" with a reason. It is never left blank.

1. Identity: driver key, implementing classes, source files, manifest key (or "none" with a reason).
2. Supported protocol versions, hardware models and firmware ranges.
3. Sources: every specification, vendor document and existing internal research document, each with
   its class.
4. Authentication and pairing.
5. Transport and message framing.
6. Discovery and identification, including what keeps a device's identity stable across rescans,
   restarts and sibling instances (DRV-DISC-01).
7. Commands: for each capability command, the wire message, the expected response, the idempotency
   class ([State-and-Command standard §7.4](./Driver-State-and-Command-Standard.md#74-idempotency-classes-retry-and-queueing-drv-cmd-03--04))
   and the retry policy.
8. State feedback: for each capability, the feedback source, the provenance it produces, the freshness
   bound, and the no-feedback behaviour.
9. Event subscriptions.
10. Timeouts, retries and rate limits.
11. Error codes and recovery behaviour.
12. Availability detection: the liveness signal and thresholds against master §5.4.
13. Security notes: credentials, secrets carried in traffic (which must be redacted), and attack surface.
14. Known limitations.
15. Validation status: level, tests, simulator coverage, physical validation records.
16. Command outcome mapping: for each command, which protocol responses mean `rejected`, whether an
    acknowledgement exists, how `confirmed` is observed and with what tolerance, and whether the driver
    can prove `not_sent` ([State-and-Command standard §7.2](./Driver-State-and-Command-Standard.md#72-outcomes-drv-cmd-01-target)).
17. Multiple instances: the scope of the protocol-native ID and anything shared between instances
    (master §5.8).
18. Configuration scopes: each key's scope, default, secret status and validation; the binding
    configuration schema (master §8 item 7; DRV-CFG-07..09).
19. Persisted data and versions (master §8 items 8–9; DRV-VER-01..03).
20. Conformance results and open deviations for this driver
    ([Conformance specification](./Driver-Conformance-Test-Specification.md),
    [DEVIATION-REGISTER.md](./DEVIATION-REGISTER.md)).
21. Applicability tags (master §2.5), each with a reason. These select the conformance tests that apply.
22. Open questions.
23. Change log.

Items 16–21 were added in the Phase 2 revision (2026-12-09). Items 1–15 keep their numbers, so earlier
references remain valid.

## 4. Reusing existing research (no duplication)

Many protocols already have in-depth research and validation documents under `docs/architecture/`
(Casambi, KNX, RTI/Denon/AVR, PJLink, Matter bridge, Devialet and others). An evidence record
**references** those documents section by section, with the evidence class of each referenced claim. It
does not copy their content. Where an existing document mixes classes (for example a design doc that
states an assumption as fact), the evidence record carries the correct tag, and the discrepancy is
noted in its Open questions.

[`../drivers.md`](../drivers.md) indexes the existing research per driver.

## 5. Location, ownership and lifecycle

- Location: `docs/driver-engineering/evidence/<driver-key>.md`, one per manifest key. A driver class
  with no manifest (see master DRV-ARCH-03) uses its protocol id, for example `evidence/shelly.md`.
- Owner: the engineer who changes the driver updates the record in the same change.
- A driver change that alters any claim covered by areas 4–12 of §3 without updating the record fails review
  (class 4 until the planned CI presence check exists).
- Records are append-only in their Change log. Superseded claims stay visible, struck through, with the
  reason.

## 6. Current status

At the baseline `dd71f64` **no evidence records exist**: the template only (DRV-EVID-01 Planned). Records are created
driver by driver, starting with the drivers touched by the provenance migration (Modbus, DALI) and KNX
(the simulator target).
