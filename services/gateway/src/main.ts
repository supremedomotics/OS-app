import net from "node:net";
import { loadConfig } from "./config.js";
import { createHubContext } from "./bootstrap.js";
import { buildServer } from "./server.js";
import { initTracing } from "./tracing.js";
import { RelayTunnelClient } from "./relay-tunnel.js";
import { OtaChecker } from "./ota.js";
import { MtlsTunnelClient, type TunnelRequest, type TunnelResponse } from "@supreme/tunnel-broker";
import { HubAgent } from "./hub-agent.js";
import { BrokerTunnelClient } from "./tunnel-client.js";
import { createSecretStore } from "./secrets.js";
import { startMdnsResponder } from "./mdns-responder.js";

/**
 * Proxy a request forwarded over the tunnel to this hub's OWN local gateway, so identity + RBAC
 * are enforced locally exactly as on the LAN. Only the public contract is reachable (the broker
 * also allow-lists, but the hub never trusts that alone).
 */
async function proxyLocal(localBaseUrl: string, req: TunnelRequest): Promise<TunnelResponse> {
  const pathname = req.path.split("?")[0] ?? "";
  if (pathname !== "/healthz" && !pathname.startsWith("/v1/")) {
    return { status: 404, headers: {}, body: JSON.stringify({ code: "not_found" }) };
  }
  try {
    const res = await fetch(`${localBaseUrl}${req.path}`, {
      method: req.method,
      headers: req.headers,
      body: req.method === "GET" || req.method === "HEAD" ? undefined : req.body,
    });
    const headers: Record<string, string> = {};
    const ct = res.headers.get("content-type");
    if (ct) headers["content-type"] = ct;
    return { status: res.status, headers, body: await res.text() };
  } catch (err) {
    return { status: 502, headers: {}, body: JSON.stringify({ code: "hub_error", message: (err as Error).message }) };
  }
}

/**
 * Hub entry point for the Supreme API Gateway. Boots the Supreme plane (identity,
 * permissions, SIL) and serves REST + WSS. Phase 0 runs the mock backend so the
 * full path is exercisable with no HA or hardware (§19).
 */
async function main(): Promise<void> {
  const config = loadConfig();
  // Tracing first so the very first request is instrumented (no-op unless configured).
  const stopTracing = initTracing({
    endpoint: config.otelEndpoint,
    serviceName: "supreme-gateway",
    serviceVersion: config.hubVersion,
  });
  const ctx = await createHubContext(config);
  const app = await buildServer(ctx);

  // Set once the direct-channel listener/responder actually start (below) — declared
  // here so `shutdown` can stop them even though it closes over this before they exist.
  let mdnsResponder: { stop(): void } | null = null;
  let directProxyServer: net.Server | null = null;

  const shutdown = async (signal: string) => {
    app.log.info({ signal }, "shutting down");
    mdnsResponder?.stop();
    directProxyServer?.close();
    await app.close();
    await ctx.shutdown();
    await stopTracing();
    process.exit(0);
  };
  process.on("SIGINT", () => void shutdown("SIGINT"));
  process.on("SIGTERM", () => void shutdown("SIGTERM"));

  // Drive automation triggers + scheduled scenes + climate + alerts + load-shifting + occupancy once
  // a minute, and proactively expire time-limited users. Each is guarded so a single failing tick
  // (e.g. a transient DB read) can't become an unhandled rejection or stall the others.
  const guard = (label: string, p: Promise<unknown>) => void p.catch((err) => app.log.warn({ err: (err as Error).message, tick: label }, "tick failed"));
  const tick = setInterval(() => {
    // First boot: the Setup Wizard hasn't commissioned a home yet, so none of the
    // home-scoped services below are wired up (see AppContext.create()'s early return).
    // Ticking them here would throw synchronously and crash the whole process.
    if (ctx.setupRequired) return;
    guard("automations", ctx.automations.tick());
    guard("scenes", ctx.sceneScheduler.tick());
    guard("climate", ctx.climateRunner.tick());
    guard("climateSchedule", ctx.climateScheduler.tick());
    guard("alerts", ctx.alertRunner.tick());
    guard("loadShift", ctx.loadShiftRunner.tick());
    guard("ventilation", ctx.ventilationRunner.tick());
    guard("estimate", ctx.consumptionEstimator.tick());
    guard("budget", ctx.budgetMonitor.tick());
    guard("intelligence", ctx.sie.tick());
    guard("occupancy", ctx.occupancy.tickNow());
    guard("backup", ctx.installer.runScheduledBackupIfDue(Date.now()));
    guard("driverConnectivity", ctx.installer.reconcileDriverConnectivity());
    guard("expiry", ctx.sweepExpiredAccess());
  }, 60_000);
  tick.unref();

  await app.listen({ host: config.host, port: config.port });
  app.log.info(
    { backend: config.backend, port: config.port },
    "Supreme API Gateway listening",
  );

  // § apps/new direct client control channel (§7272 convention) — the SAME gateway
  // API, reachable on a second fixed port so a Mobile/Touch Panel client that found
  // this hub via mDNS can connect directly, without Caddy/443 in the loop.
  // `directPort: 0` (e.g. some test harnesses) disables this second listener
  // entirely.
  //
  // § production defect fix — this does NOT call `app.listen()` a second time.
  // Fastify v5 refuses that outright (confirmed live: every restart crash-looped
  // with `FastifyError: Fastify is already listening` / `FST_ERR_REOPENED_SERVER`
  // until systemd's restart-rate limit tripped and the deploy auto-rolled back).
  // A raw TCP byte-for-byte proxy to the already-listening main port sidesteps
  // Fastify's one-listen-per-instance rule entirely — it doesn't touch Fastify at
  // all, so it transparently carries both plain HTTP and WebSocket upgrades (the
  // "same REST/WSS API" promise) without needing any HTTP-semantic logic of its
  // own, unlike the existing `proxyLocal()` above (which only proxies REST, for
  // the tunnel broker's different, request/response-shaped need).
  if (config.directPort > 0) {
    const directProxy = net.createServer((client) => {
      const upstream = net.connect(config.port, "127.0.0.1");
      client.pipe(upstream);
      upstream.pipe(client);
      const closeBoth = () => {
        client.destroy();
        upstream.destroy();
      };
      client.on("error", closeBoth);
      upstream.on("error", closeBoth);
    });
    directProxy.on("error", (err) => app.log.error({ err: err.message, port: config.directPort }, "direct client channel proxy failed"));
    await new Promise<void>((resolve) => directProxy.listen(config.directPort, config.host, resolve));
    directProxyServer = directProxy;
    app.log.info({ port: config.directPort }, "Supreme API Gateway also listening (direct client channel)");

    // Hub-side mDNS responder (§Phase9-2) — the missing half of apps/new's already-real
    // MdnsHubDiscovery. Uses a stable local hub identity that exists independent of cloud
    // registry enrollment (invariant I1: local-first, zero internet dependency) and
    // independent of Setup Wizard commissioning (a fresh client needs to FIND the hub
    // before a home even exists, so `projectId` is simply omitted until one does).
    // The ONE identity the context already loaded (and signs tokens with): advertising a second,
    // separately loaded copy could name a different Hub than the one that issues authorizations.
    mdnsResponder = startMdnsResponder({
      hubId: ctx.hubIdentity.hubUuid,
      projectId: ctx.setupRequired ? undefined : ctx.homeId,
      protocolVersion: config.hubVersion,
      port: config.directPort,
      onLog: (message) => app.log.info({}, message),
    });
  }

  // Remote access (§8): dial out to the cloud relay and hold the tunnel open. Outbound
  // only — no inbound ports. Off-LAN clients reach this hub through the relay.
  if (config.relayUrl && config.relayToken) {
    const tunnel = new RelayTunnelClient({
      relayUrl: config.relayUrl,
      homeId: ctx.homeId,
      token: config.relayToken,
      localBaseUrl: `http://127.0.0.1:${config.port}`,
    });
    tunnel.start();
    app.log.info({ relay: config.relayUrl }, "remote-access tunnel started");
  }

  // Zero-touch cloud provisioning (ADR 0008): on boot, generate the hub's cryptographic
  // identity (once) and enroll with the cloud Hub Registry. Non-fatal and outbound-only —
  // the hub runs fully locally if the cloud is unreachable (invariant I1). Until the owner
  // claims the hub, we surface a claim code in the logs (the Setup Wizard renders it in-app).
  if (config.hubRegistryUrl) {
    const agent = new HubAgent({
      store: createSecretStore(config.secretsDir || undefined),
      registryUrl: config.hubRegistryUrl,
      model: config.hubModel,
      fwVersion: config.hubVersion,
      log: (msg, meta) => app.log.info(meta ?? {}, msg),
    });
    const localBaseUrl = `http://127.0.0.1:${config.port}`;
    let tunnel: { stop(): void } | null = null;
    const provision = async () => {
      const state = await agent.ensureEnrolled();
      if (!state.enrolled) return;
      const claim = await agent.requestClaimCode();
      if (claim) app.log.info({ hubUuid: agent.hubUuid, claimCode: claim.code }, "hub awaiting owner claim");
      if (tunnel) return;
      // Remote access (ADR 0009): once enrolled, dial OUT to the zero-trust Tunnel Broker and
      // hold the connection open. Outbound only — no inbound ports. Prefer the real device-cert
      // mTLS transport when the registry issued X.509 material; fall back to the WS client where
      // mTLS isn't available. Off-LAN clients reach this hub through the broker; the hub
      // re-validates identity locally for every request.
      if (state.mtls) {
        const [host, portStr] = state.mtls.endpoint.split(":");
        const mtls = new MtlsTunnelClient({
          host: host ?? "127.0.0.1",
          port: Number(portStr ?? 8443),
          servername: host ?? "127.0.0.1",
          cert: state.mtls.deviceCert,
          key: state.mtls.deviceKey,
          caCert: state.mtls.caCert,
          onRequest: (req) => proxyLocal(localBaseUrl, req),
          onReady: () => app.log.info({ endpoint: state.mtls!.endpoint }, "remote-access tunnel established (mTLS)"),
        });
        mtls.start();
        tunnel = mtls;
      } else if (state.credential && state.brokerEndpoint) {
        const ws = new BrokerTunnelClient({
          brokerUrl: state.brokerEndpoint,
          identity: state.identity,
          credential: state.credential,
          localBaseUrl,
          onReady: () => app.log.info({ broker: state.brokerEndpoint }, "remote-access tunnel established (ws)"),
        });
        ws.start();
        tunnel = ws;
      }
    };
    void provision();
    // Re-check periodically to renew the credential before expiry and keep presence fresh.
    const enrollTimer = setInterval(() => void provision(), 6 * 60 * 60 * 1000);
    enrollTimer.unref();
  }

  // OTA (§14): periodically check the signed release channel and log when an update is
  // available. Detection only — the OS updater applies it (staged + rollback-safe).
  if (config.otaUrl && config.otaPublicKey) {
    const ota = new OtaChecker({
      url: config.otaUrl,
      publicKeyPem: config.otaPublicKey,
      currentVersion: config.hubVersion,
    });
    const checkOta = () =>
      void ota
        .check()
        .then((r) => {
          if (r.updateAvailable) app.log.info({ latest: r.latest?.version }, "hub update available");
        })
        .catch((err) => app.log.warn({ err: (err as Error).message }, "ota check failed"));
    checkOta();
    const otaTimer = setInterval(checkOta, 6 * 60 * 60 * 1000);
    otaTimer.unref();
  }
}

main().catch((err) => {
  console.error("fatal: gateway failed to start", err);
  process.exit(1);
});
