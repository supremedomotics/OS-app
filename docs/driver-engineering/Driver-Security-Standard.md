# Driver Security Standard

> **Authority:** supporting standard under the
> [Master Standard](./SUPREMEOS-DRIVER-ENGINEERING-MASTER-STANDARD.md) (§0). It governs DRV-SEC-01
> to -08 and specifies the content of DRV-DIAG-03 and the authorization model that gate RG-3 checks.
> Status and enforcement class live only in the master register.
>
> **Scope:** official first-party drivers only. SupremeOS has no external driver ecosystem: no loader,
> no sandbox, no upload or publishing path. Introducing one requires its own ADR and its own security
> standard first (DRV-SEC-08). First-party status exempts a driver from nothing in this document.

---

## 1. Threat model (summary)

A driver parses untrusted bytes from devices and networks that SupremeOS does not control. It holds
credentials for those devices and accounts, and it can physically actuate the home (locks, gates,
heating, power). The relevant attackers are:

- a hostile or compromised device on the LAN;
- a user exceeding their role;
- leaked diagnostics or logs;
- a tampered release or dependency;
- a compromised Hub being used to reach other customers' systems.

## 2. Credentials (DRV-SEC-01, DRV-SEC-02)

1. **At rest:** configuration fields marked `secret` in the manifest `configSchema` are encrypted
   (AES-256-GCM) before storage and masked in every API response. *Implemented:*
   `services/drivers/src/secret-store.ts` (with tests).
2. **Access:** only the owning driver decrypts and uses a credential. A credential never crosses the SIL
   upward and never appears in a `DiscoveredDevice`, state event, diagnostic snapshot or trace.
3. **Per-site credentials (DEC-013, Proposed):** no credential may grant access to more than one
   customer site.
   - **Recorded deviation, not accepted as permanent architecture:** a single Casambi cloud fleet
     account (API key, email, password) is rendered for every Hub by
     `.github/workflows/casambi-credentials.yml`. A compromised Hub exposes that account.
   - **Before redesigning, verify** what the vendor's authorization model allows: per-site users,
     network sharing and role scoping, per-site API keys, revocation. Record each answer with its
     evidence class (`[DOC]` / `[VENDOR]`) in the Casambi evidence record. The target design is then
     chosen from what is genuinely supported.
4. **Rotation and revocation:** every credential type has a documented rotation path that needs no
   driver code change. Where the vendor supports revocation, revoking one site's credential must not
   affect other sites.
5. **Protocol defaults:** where a protocol has a well-known default credential (for example a Lutron
   integration login), the default must be overridable in configuration, and the evidence record states
   the risk of leaving it unchanged.
6. **Distribution:** credentials are never committed, never baked into release artifacts, and never
   shared through chat or tickets.

## 3. Authorization of driver-related routes (DRV-SEC-03; checked by RG-3)

Roles are the `UserType` values in `packages/domain-model/src/users.ts`: `master`, `admin`,
`homeowner`, `family`, `child`, `guest`, `staff`, `installer`, `service_engineer`, `developer`.

| Route or action | Required (target) | Current |
|---|---|---|
| `POST /v1/devices/:id/command` | The permission service's `control` decision for the device | Implemented (`routes/devices.ts:66`) |
| `GET /v1/devices/:id/diagnostics` | `view` plus a role in {master, admin, installer, service_engineer, developer} | `view` only (`routes/devices.ts`). Developer Mode is a **client-side** gate only |
| `GET /v1/devices/:id/diagnostics/trace`, `…/diagnostics/export`, `…/diagnostics/knx-feedback` | **Server-side Developer Mode on** **and** a role in {master, installer, service_engineer, developer} | `view` only. **Fails RG-3** |
| `POST /v1/devices/:id/raw-command` | **Server-side Developer Mode on** **and** a role in {master, installer, service_engineer, developer}; token validated per §8 | `control` only (`routes/devices.ts:338`). **Fails RG-3** |
| Driver install, configure, enable/disable, update, rollback, uninstall | A role in {master, admin, installer} | **Unverified** (not inspected when this standard was written) |
| Reading driver secret fields | Never returned. Write-only. | Implemented (masking) |

The role sets above are this standard's proposed defaults (DEC-017, Proposed). Changing them requires editing this table (master
§0.3). Developer Mode state already exists server-side (`routes/installer.ts` `setDevMode`, locked by
`SUPREME_DEV_MODE_LOCKED`). The gap is that the device diagnostic and raw routes do not consult it.

## 4. Network scope and local-first operation

1. Physical LAN sockets are owned by `supreme-lan` (ADR 0022; DRV-SEC-06). The structural guard that
   would enforce this is open (`TODO.md`).
2. A driver connects only to hosts it was configured with or discovered on the local network, plus any
   vendor cloud endpoints its evidence record declares.
3. **Core local operation never depends on the cloud.** A driver whose protocol is cloud-only (a vendor
   cloud seam) declares that in its evidence record and in `drivers.md`. It is never on the critical
   path for any other driver.
4. Drivers open no listening ports on non-loopback interfaces, except where the protocol requires one
   (for example UDP event push). Each such case is declared in the evidence record.

## 5. Logging, diagnostics and redaction (DRV-DIAG-03, DRV-DIAG-05)

1. **Never recorded:** passwords, API keys, tokens, session keys, pairing PINs or keys, network keys,
   and credential-bearing protocol lines (for example a Telnet login response).
2. **Redaction happens before recording,** not at export. `PacketRecorder` and
   `DriverDiagnosticsTracker` record what they are given, so callers must redact. A shared redaction
   utility, plus each protocol's list of secret-bearing message types (in its evidence record), is
   **planned**.
3. **Redaction test (planned):** sentinel values are injected into every `secret` configuration field
   and every credential-bearing protocol exchange under each driver's harness. The test asserts the
   sentinels are absent from: logs, `getTrace`, `exportDiagnosticsLog`, `getDiagnostics`, every
   diagnostic route response, and support bundles.
4. **Personal data:** device names, room names, IP and MAC addresses and media metadata may appear in
   diagnostics only behind the authorization in §3. Per-event state payloads are not logged at info
   level in production (DRV-DIAG-05). The Matter bridge `console.log` "TRACE F->G"
   (`services/gateway/src/context.ts:1221`) currently violates this.

## 6. Input validation and parser safety (DRV-SEC-05)

1. Every inbound frame is length-checked before it is parsed. Line and stream buffers have a maximum
   size, and are reset with a diagnostic event when it is exceeded.
2. Parsers never `eval`, never build regular expressions from device input, and never use device input
   as a filesystem path or shell argument.
3. Numeric fields are range-checked before they are mapped to capability state; an out-of-range value
   becomes `unknown`, not a clamped definite value, unless the evidence record documents clamping.
4. Discovery responses (SSDP, mDNS, UPnP descriptions) are untrusted. Fetched documents are size-limited
   and time-limited. Known open item: the HEOS `queryPlayers()` unbounded discovery buffer (`TODO.md`).
5. Parser fuzzing is test layer 10 (Validation standard §2).

## 7. Resource limits and failure containment

1. Every network call a driver makes has a timeout.
2. A driver exception never crashes the Hub process. Socket error handlers are always attached.
   Whether every driver attaches them is **unverified** at the baseline.
3. One driver's failure does not affect other drivers (DRV-ISO-01).
4. Queues and caches are bounded (DRV-DIAG-02; State standard §7.4).
5. Drivers write to the filesystem only inside the Hub's designated data directory. **Unverified** at
   adoption.

## 8. Wire-level escape hatches (DRV-SEC-04)

`sendRaw` and any similar pass-through:

- is authorized per §3 (server-side Developer Mode plus role);
- rejects tokens containing CR, LF, NUL or any other control character, and enforces the protocol's own
  token grammar where one exists;
- writes to the target device's connection only;
- is audit-logged with the user, device and token. The token itself is redacted only if it can carry
  credentials.

*Current:* AVR is the only implementer (`avr-driver.ts:447-459`). It appends `\r` to an unfiltered token.
**Fails.**

## 9. Supply chain (DRV-SEC-07)

1. Release builds install with a frozen lockfile (`release.yml` uses `--frozen-lockfile`). The `ci.yml`
   jobs use `--frozen-lockfile=false`, so CI does not prove the lockfile.
2. High or Critical findings from `pnpm audit` and Trivy fail CI, with a reviewed and expiring allowlist.
   *Current:* both are report-only (`ci.yml:98,109`).
3. Third-party GitHub Actions are pinned to a verified version or commit.
4. Adding or upgrading a protocol library (for example a KNX, Matter, Zigbee or Sonos client) requires
   noting it in the driver's evidence record (maintainer, licence, native code, network behaviour).

## 10. Artifact integrity, installation, update and rollback

Governed by the Validation standard §8.1 and master gate RG-4. In short:

- the signed release artifact is the only trust anchor for driver code;
- keys generated at Hub boot are never release trust;
- the production installer refuses unsigned releases;
- `infra/native-linux/update.sh` provides automatic rollback to the previous release.

## 11. Third-party or external drivers (DRV-SEC-08)

Not permitted. There is no external loader, sandbox, scanner, publishing path or integrator upload
permission, and none may be introduced under this standard. `DriverChannel` values other than `official`
are slated for removal (Validation standard §8.2).
