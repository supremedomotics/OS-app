# ADR 0004 — Driver Store trust model & offline licensing

- Status: **Accepted**
- Date: 2026-06-04
- Context: Phase 2 (Installer & Drivers) — §9, §12, §13.

## Decision

All driver bundles and license tokens are **Ed25519-signed** and verified on the
hub **offline**, rooted in `@supreme/crypto`:

- **Drivers.** A `SignedDriverBundle` = a `DriverManifest` + content hash + an
  Ed25519 signature over the canonical bundle, plus a `signingKeyId`. The hub's
  `DriverManager` installs a driver only after (1) verifying the signature against
  a **trusted publisher key** it holds for that `signingKeyId`, and (2) confirming
  any required SKU is entitled by the active license. It also enforces lifecycle
  (yanked versions refuse to install) and the **Matter opt-in** (ships disabled).
- **Licensing.** A `License` is a signed payload (`{ homeId, sku, seats, features,
  expiresAt }`). The hub validates it against the embedded Supreme licensing public
  key with **no network call**, binding it to the hub's `homeId` and honoring
  expiry — so an air-gapped install stays correctly licensed. SKU tiers expand
  (`estate ⊃ pro ⊃ essential`) when deciding driver entitlement.
- **Backups.** A backup is the full Supreme system-of-record dumped to JSON and
  signed with the hub backup key; restore verifies the signature before touching
  any data and inserts tables in FK-topological order.

In development (and tests) the gateway generates ephemeral keypairs and seeds a
self-signed first-party catalog, so the entire installer surface is exercisable
offline. Production injects the real Supreme store + licensing public keys at the
hub boot edge — exactly like the HA token.

## Rationale

- A luxury, local-first appliance cannot depend on the cloud to gate drivers or
  validate licenses; signatures give integrity + authenticity without connectivity.
- Confining backend knowledge to the SIL (ADR 0001) extends to drivers: a driver
  declares a Supreme **capability** manifest, so a Phase-1 driver that wraps an HA
  integration can be swapped for a native one with no change above the SIL.

## Consequences

- Key management matters: trusted publisher keys and the licensing public key are
  configuration; the certification pipeline (`lintManifest` → sandbox → scan →
  `signBundle`) holds the publisher private keys, never the hub.
- Cross-hub backup restore requires preserving the hub backup key (sealed store);
  cross-hub *migration* uses Project Export instead.

## Amendment — 2026-12-08: driver trust as actually implemented

Status: the **driver** part of this decision is amended. Licensing and backup are unchanged by this
amendment. The governing requirements are now the
[Driver Engineering Master Standard](../../driver-engineering/SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md)
(DRV-REL-01..05, gate RG-4) and the
[Validation and Certification Standard §8](../../driver-engineering/Driver-Validation-and-Certification-Standard.md#8-release-process).

Verified against the code (`native-linux` at `dd71f64`). The Decision above does not describe how
driver trust works today:

- The gateway **always** generates a keypair at boot, signs a catalog built in-process from
  `FIRST_PARTY_MANIFESTS` with it, and trusts that `"supreme-dev-store"` key, **in production as well as
  development**. A configured production store key is only added alongside it
  (`services/gateway/src/installer-context.ts:451-458`).
- The signed "payload" is the placeholder string `first-party:<key>@<version>`
  (`services/drivers/src/catalog.ts:48`). `verifyBundle` is called without a payload
  (`services/drivers/src/driver-manager.ts:345`), so the content hash is never checked.
- Driver code is compiled into the Hub release. `DriverManager.update()` and `rollback()` change only the
  recorded version (`driver-manager.ts:277-300`).
- The "certification pipeline (`lintManifest` → sandbox → scan → `signBundle`)" in Consequences does
  not exist: there is no sandbox and no driver security scan, and `lintManifest` is not run in CI.

Proposed amendment (2026-12-08). **No approval is recorded for it.** An earlier draft labelled it
"owner-approved"; no traceable approval exists (DECISIONS.md §4). Items 1–2 are DEC-009, item 3 is
DEC-007, item 4 is DEC-010 — all **Proposed**. Until they are accepted, the Accepted text of this ADR
above stays in force where it conflicts (master standard §10.4). Item 1 describes the installer's
existing behaviour, which is implemented; the decision to treat it as the sole trust anchor is what is
proposed. Item 3 is refined by DEC-007: certification is tied to the signed Hub release that ships the
driver.

1. The trust anchor for driver code is the **signed release artifact** (Ed25519 preferred, OpenPGP
   alternative) with SHA-256 verification. The production installer already refuses unsigned releases
   (`infra/native-linux/lib/deploy-steps.sh`). This is implemented.
2. Keys generated at Hub boot never constitute release or driver trust in production (DRV-REL-02,
   RG-4 (c)). Removing the boot-key trust from production builds is planned code work.
3. Each driver's certification is a per-driver certification record (Validation standard §7), not a
   Store signature.
4. Only the `official` channel exists. `community`, `certified` and `beta` are to be removed
   (DRV-REL-03).
