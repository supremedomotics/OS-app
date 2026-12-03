/**
 * A real gateway reachable BOTH directly (the LAN) and through a real Tunnel Broker (remote), for
 * client integration tests of the remote path. Nothing is faked: the broker runs its default
 * authorizer (a Mobile-authorization token signed by this Hub, unexpired, scoped to this Hub), the
 * Hub dials out and authenticates with its device credential, and `/v1/route/:hubId/*` forwards over
 * the tunnel to the gateway. The device layer is the gateway's built-in mock backend.
 *
 * Prints ONE line of JSON when ready, then serves until killed:
 *
 *   {"hubBase":"http://127.0.0.1:P","brokerBase":"http://127.0.0.1:Q","hubId":"…","ownerLogin":{…}}
 *
 *   pnpm --filter @supreme/gateway exec tsx tools/test-hub-broker.ts
 */
import { buildEnrollmentRequest, DevHubCA, generateHubIdentity } from "@supreme/hub-identity";
import { buildTunnelBrokerServer } from "@supreme/tunnel-broker";
import { AppContext, buildServer, loadConfig } from "../src/index.js";
import { BrokerTunnelClient } from "../src/tunnel-client.js";

const ca = DevHubCA.generate();
const identity = generateHubIdentity();
const credential = ca.issue(
  buildEnrollmentRequest(identity, { model: "Hub Pro", fwVersion: "0.4.0" }, { kind: "factory", evidence: "sig" }),
);

const broker = buildTunnelBrokerServer({ caPublicKey: ca.caPublicKey, logLevel: "silent" });
await broker.listen({ host: "127.0.0.1", port: 0 });
const ba = broker.server.address();
const brokerBase = `http://127.0.0.1:${typeof ba === "object" && ba ? ba.port : 0}`;

const ctx = await AppContext.create(loadConfig({ SUPREME_PORT: "0", SUPREME_LOG_LEVEL: "silent" }), { hubIdentity: identity });
const hub = await buildServer(ctx);
await hub.listen({ host: "127.0.0.1", port: 0 });
const ha = hub.server.address();
const hubPort = typeof ha === "object" && ha ? ha.port : 0;

let tunnel!: BrokerTunnelClient;
await new Promise<void>((ready) => {
  tunnel = new BrokerTunnelClient({
    brokerUrl: brokerBase,
    identity,
    credential,
    localBaseUrl: `http://127.0.0.1:${hubPort}`,
    onReady: () => ready(),
  });
  tunnel.start();
});

console.log(
  JSON.stringify({
    hubBase: `http://127.0.0.1:${hubPort}`,
    brokerBase,
    hubId: identity.hubUuid,
    ownerLogin: { email: "owner@supreme.local", password: "supreme-owner-demo-pass" },
  }),
);

const stop = async () => {
  tunnel.stop();
  await hub.close();
  await ctx.shutdown();
  await broker.close();
  process.exit(0);
};
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
