import { createServer, type AddressInfo, type Server } from "node:net";
import ModbusRTU from "modbus-serial";
import type { DeviceId } from "@supreme/domain-model";
import type { BackendStateEvent } from "@supreme/integration-layer";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ModbusProtocolDriver } from "./modbus-driver.js";

/**
 * Drives the real Modbus TCP driver against an in-process Modbus server (a real
 * coil + holding-register store) — exercising actual Modbus framing end-to-end with
 * no hardware. Proves: writeCoil drives a relay (onoff), and polling a holding
 * register surfaces a scaled sensor reading as a Supreme capability event.
 */
const { ServerTCP } = ModbusRTU as unknown as {
  ServerTCP: new (vector: object, opts: { host: string; port: number; unitID: number }) => {
    close: (cb?: () => void) => void;
  };
};

describe("ModbusProtocolDriver (in-process Modbus server)", () => {
  // Backing store: one coil (relay) + one holding register (energy meter, 0.1 kWh/LSB).
  const coils: Record<number, boolean> = { 0: false };
  const holding: Record<number, number> = { 100: 2304 };
  let server: { close: (cb?: () => void) => void };
  let driver: ModbusProtocolDriver;
  let port = 0;

  beforeAll(async () => {
    port = 15020 + Math.floor(Math.random() * 1000);
    const vector = {
      getCoil: (addr: number) => coils[addr] ?? false,
      setCoil: (addr: number, value: boolean) => {
        coils[addr] = value;
      },
      getHoldingRegister: (addr: number) => holding[addr] ?? 0,
      getInputRegister: (addr: number) => holding[addr] ?? 0,
    };
    server = new ServerTCP(vector, { host: "127.0.0.1", port, unitID: 1 });
    await new Promise((r) => setTimeout(r, 150)); // let the server bind

    driver = new ModbusProtocolDriver({
      host: "127.0.0.1",
      port,
      pollMs: 1_000_000, // we drive poll() manually for determinism
    });
    await driver.connect();
  });
  afterAll(async () => {
    await driver.disconnect();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });

  it("writes a coil for onoff and reads a scaled holding register as a sensor", async () => {
    const relay = "device-pump-1" as DeviceId;
    const meter = "device-meter-1" as DeviceId;
    await driver.bind({ deviceId: relay, capability: "onoff", address: "0", config: { type: "coil" } });
    await driver.bind({
      deviceId: meter,
      capability: "sensor",
      address: "100",
      config: { type: "holding", scale: 0.1, unit: "kWh", measure: "energy" },
    });

    const events: BackendStateEvent[] = [];
    driver.onState((e) => events.push(e));

    // Command the relay → the real coil flips on the server.
    await driver.command(relay, { capability: "onoff", action: "on" });
    expect(coils[0]).toBe(true);

    // Poll → the meter register (2304 * 0.1) surfaces as a sensor reading.
    await driver.poll();
    const sensor = events.find((e) => e.capability === "sensor");
    expect(sensor?.state).toEqual({ kind: "sensor", value: 230.4, unit: "kWh", measure: "energy" });
    expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: true });

    // A second poll with no change emits no duplicate sensor event.
    const before = events.length;
    await driver.poll();
    expect(events.length).toBe(before);
  });
});

/**
 * State provenance regression (driver master standard DRV-STATE-02). A successful Write Single
 * Coil response echoes the request: it is not the device's state. This server's coils can reject
 * a write (a real Modbus exception response) or acknowledge it without changing (an interlocked
 * output), so a written value wrongly published as observed state would be visible. Software
 * evidence only: an in-process server, not hardware.
 */
describe("ModbusProtocolDriver state provenance (in-process Modbus server)", () => {
  const coils: Record<number, boolean> = {};
  /** A write to these addresses gets a Modbus exception response (0x04, slave device failure). */
  const rejectWritesTo = new Set<number>();
  /** A write to these addresses is acknowledged but the coil does not change. */
  const ignoreWritesTo = new Set<number>();
  let server: { close: (cb?: () => void) => void };
  let driver: ModbusProtocolDriver;
  let port = 0;

  beforeAll(async () => {
    port = 16100 + Math.floor(Math.random() * 900);
    const vector = {
      getCoil: (addr: number) => coils[addr] ?? false,
      setCoil: (addr: number, value: boolean) => {
        if (rejectWritesTo.has(addr)) throw new Error("slave device failure");
        if (ignoreWritesTo.has(addr)) return;
        coils[addr] = value;
      },
      getHoldingRegister: () => 0,
      getInputRegister: () => 0,
    };
    server = new ServerTCP(vector, { host: "127.0.0.1", port, unitID: 1 });
    await new Promise((r) => setTimeout(r, 150)); // let the server bind

    driver = new ModbusProtocolDriver({ host: "127.0.0.1", port, pollMs: 1_000_000 });
    await driver.connect();
  });
  afterAll(async () => {
    await driver.disconnect();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });

  /** Binds `deviceId` to coil `address` and collects only that device's state events. */
  async function bindRelay(deviceId: DeviceId, address: number): Promise<{ events: BackendStateEvent[]; stop: () => void }> {
    await driver.bind({ deviceId, capability: "onoff", address: String(address), config: { type: "coil" } });
    const events: BackendStateEvent[] = [];
    const stop = driver.onState((e) => {
      if (e.deviceId === deviceId) events.push(e);
    });
    return { events, stop: () => void stop() };
  }
  const observed = (events: BackendStateEvent[]) => events.filter((e) => (e.provenance ?? "observed") === "observed");

  it("a successful write publishes the requested value as commanded, never observed, and does not store it", async () => {
    const relay = "device-prov-relay-1" as DeviceId;
    const { events, stop } = await bindRelay(relay, 10);
    try {
      await driver.command(relay, { capability: "onoff", action: "on" });
      expect(coils[10]).toBe(true); // the write really reached the server

      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({ provenance: "commanded", state: { kind: "onoff", on: true } });
      expect(observed(events)).toEqual([]);
      // What was asked for is not the device's state.
      expect(driver.getState(relay, "onoff")).toBeNull();
    } finally {
      stop();
    }
  });

  it("a readback after the write is published as observed and becomes the device's state", async () => {
    const relay = "device-prov-relay-2" as DeviceId;
    const { events, stop } = await bindRelay(relay, 11);
    try {
      await driver.command(relay, { capability: "onoff", action: "on" });
      await driver.poll();

      expect(events.map((e) => e.provenance)).toEqual(["commanded", "observed"]);
      expect(observed(events)).toHaveLength(1);
      expect(observed(events)[0]?.state).toEqual({ kind: "onoff", on: true });
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: true });
    } finally {
      stop();
    }
  });

  it("a write the device acknowledges but does not act on never becomes observed state", async () => {
    const relay = "device-prov-relay-3" as DeviceId;
    ignoreWritesTo.add(12);
    const { events, stop } = await bindRelay(relay, 12);
    try {
      await driver.poll(); // the device reports off
      await driver.command(relay, { capability: "onoff", action: "on" }); // acknowledged, not acted on
      expect(coils[12]).toBeUndefined();
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: false });

      await driver.poll(); // the device still reports off
      expect(observed(events).map((e) => e.state)).toEqual([{ kind: "onoff", on: false }]);
      expect(events.filter((e) => e.provenance === "commanded").map((e) => e.state)).toEqual([
        { kind: "onoff", on: true },
      ]);
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: false });
    } finally {
      stop();
    }
  });

  it("a rejected write throws and publishes no state of any kind", async () => {
    const relay = "device-prov-relay-4" as DeviceId;
    rejectWritesTo.add(13);
    const { events, stop } = await bindRelay(relay, 13);
    try {
      await expect(driver.command(relay, { capability: "onoff", action: "on" })).rejects.toThrow();
      expect(coils[13]).toBeUndefined();
      expect(events).toEqual([]);
      expect(driver.getState(relay, "onoff")).toBeNull();
    } finally {
      stop();
    }
  });

  it("toggle inverts the state the device last reported, not a value that was only commanded", async () => {
    const relay = "device-prov-relay-5" as DeviceId;
    ignoreWritesTo.add(14); // an interlocked output: stays off whatever is written
    const { events, stop } = await bindRelay(relay, 14);
    try {
      await driver.poll(); // the device reports off
      await driver.command(relay, { capability: "onoff", action: "toggle" });
      await driver.command(relay, { capability: "onoff", action: "toggle" });

      // The device still reports off, so both toggles ask for on.
      expect(events.filter((e) => e.provenance === "commanded").map((e) => e.state)).toEqual([
        { kind: "onoff", on: true },
        { kind: "onoff", on: true },
      ]);
    } finally {
      stop();
    }
  });
});

/**
 * A raw Modbus TCP responder that sends exact response bytes, so the real client and the driver's
 * real poll path see them. `reply(fc, address)` returns the bytes after the function code; anything
 * it does not answer gets exception 0x02 (illegal data address).
 */
async function startRawModbusServer(
  reply: (fc: number, address: number) => Buffer | undefined,
): Promise<{ server: Server; port: number }> {
  const server = createServer((sock) => {
    let pending = Buffer.alloc(0);
    sock.on("error", () => {});
    sock.on("data", (chunk) => {
      pending = Buffer.concat([pending, chunk]);
      while (pending.length >= 6 && pending.length >= 6 + pending.readUInt16BE(4)) {
        const frame = pending.subarray(0, 6 + pending.readUInt16BE(4));
        pending = pending.subarray(frame.length);
        const unit = frame.readUInt8(6);
        const fc = frame.readUInt8(7);
        const body = reply(fc, frame.readUInt16BE(8));
        const pdu = body ? Buffer.concat([Buffer.from([unit, fc]), body]) : Buffer.from([unit, fc | 0x80, 0x02]);
        const mbap = Buffer.alloc(6);
        mbap.writeUInt16BE(frame.readUInt16BE(0), 0); // echo the transaction id
        mbap.writeUInt16BE(pdu.length, 4);
        sock.write(Buffer.concat([mbap, pdu]));
      }
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { server, port: (server.address() as AddressInfo).port };
}

/**
 * Malformed register responses (driver master standard DRV-STATE-04: a missing value is never
 * encoded as a definite one). modbus-serial checks a response's total frame length and CRC, but
 * decodes registers from the response's own byte-count field without checking it against the
 * quantity requested. This raw Modbus TCP responder sends exact response bytes so the real client
 * and the driver's real poll path see them. Software evidence only, not hardware.
 */
describe("ModbusProtocolDriver malformed register responses (raw Modbus TCP responder)", () => {
  /** Register address → the response bytes after the function code (byte count + data). */
  const replies = new Map<number, Buffer>();
  let server: Server;
  let driver: ModbusProtocolDriver;

  /** A well-formed FC03/FC04 body carrying `values`. */
  const registers = (...values: number[]): Buffer => {
    const body = Buffer.alloc(1 + values.length * 2);
    body.writeUInt8(values.length * 2, 0);
    values.forEach((v, i) => body.writeUInt16BE(v, 1 + i * 2));
    return body;
  };
  /** Byte count 0, padded so the frame is the length a 1-register reply must have. */
  const EMPTY_BUT_FULL_LENGTH = Buffer.from([0x00, 0x00, 0x00]);

  beforeAll(async () => {
    let port: number;
    ({ server, port } = await startRawModbusServer((fc, address) => (fc === 3 || fc === 4 ? replies.get(address) : undefined)));
    driver = new ModbusProtocolDriver({ host: "127.0.0.1", port, pollMs: 1_000_000 });
    await driver.connect();
  });
  afterAll(async () => {
    await driver.disconnect();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });

  /** Binds `deviceId` as a sensor on register `address` and collects only its state events. */
  async function bindSensor(
    deviceId: DeviceId,
    address: number,
    type: "holding" | "input" = "holding",
  ): Promise<{ events: BackendStateEvent[]; stop: () => void }> {
    await driver.bind({
      deviceId,
      capability: "sensor",
      address: String(address),
      config: { type, scale: 0.1, unit: "kWh", measure: "energy" },
    });
    const events: BackendStateEvent[] = [];
    const stop = driver.onState((e) => {
      if (e.deviceId === deviceId) events.push(e);
    });
    return { events, stop: () => void stop() };
  }

  it("a valid register is scaled and published as observed, as before", async () => {
    const meter = "device-raw-meter-valid" as DeviceId;
    replies.set(200, registers(2304));
    const { events, stop } = await bindSensor(meter, 200);
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({
        provenance: "observed",
        state: { kind: "sensor", value: 230.4, unit: "kWh", measure: "energy" },
      });
      expect(driver.getState(meter, "sensor")).toEqual({ kind: "sensor", value: 230.4, unit: "kWh", measure: "energy" });
    } finally {
      stop();
    }
  });

  it("a legitimate register value of zero is still published as zero", async () => {
    const meter = "device-raw-meter-zero" as DeviceId;
    replies.set(201, registers(0));
    const { events, stop } = await bindSensor(meter, 201);
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({ provenance: "observed", state: { kind: "sensor", value: 0 } });
      expect(driver.getState(meter, "sensor")).toMatchObject({ kind: "sensor", value: 0 });
    } finally {
      stop();
    }
  });

  it("an empty register response (byte count 0) publishes nothing and stores nothing", async () => {
    const holding = "device-raw-meter-empty-fc03" as DeviceId;
    const input = "device-raw-meter-empty-fc04" as DeviceId;
    replies.set(202, EMPTY_BUT_FULL_LENGTH);
    replies.set(203, EMPTY_BUT_FULL_LENGTH);
    const h = await bindSensor(holding, 202, "holding");
    const i = await bindSensor(input, 203, "input");
    try {
      await driver.poll();
      expect(h.events).toEqual([]);
      expect(i.events).toEqual([]);
      expect(driver.getState(holding, "sensor")).toBeNull();
      expect(driver.getState(input, "sensor")).toBeNull();
    } finally {
      h.stop();
      i.stop();
    }
  });

  it("a frame too short to hold the register is rejected and publishes nothing", async () => {
    const meter = "device-raw-meter-short" as DeviceId;
    replies.set(204, Buffer.from([0x00])); // byte count 0 and no data bytes at all
    const { events, stop } = await bindSensor(meter, 204);
    try {
      await driver.poll();
      expect(events).toEqual([]);
      expect(driver.getState(meter, "sensor")).toBeNull();
    } finally {
      stop();
    }
  });

  it("an empty response leaves the previous valid reading in place without republishing it", async () => {
    const meter = "device-raw-meter-keep" as DeviceId;
    replies.set(205, registers(1234));
    const { events, stop } = await bindSensor(meter, 205);
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      const before = driver.getState(meter, "sensor");
      expect(before).toMatchObject({ kind: "sensor", value: 123.4 });

      replies.set(205, EMPTY_BUT_FULL_LENGTH);
      await driver.poll();
      expect(events).toHaveLength(1); // no new event, so no refreshed timestamp either
      expect(driver.getState(meter, "sensor")).toEqual(before);
    } finally {
      stop();
    }
  });

  it("a byte count that does not match the registers carried is rejected, not partially decoded", async () => {
    const claimsTwo = "device-raw-meter-claims-two" as DeviceId;
    const odd = "device-raw-meter-odd-count" as DeviceId;
    // Byte count 4 (two registers) in a frame that carries one: the decoder would read the CRC as
    // the second register.
    replies.set(206, Buffer.from([0x04, 0x09, 0x00]));
    // Byte count 1: half a register.
    replies.set(207, Buffer.from([0x01, 0x09, 0x00]));
    const a = await bindSensor(claimsTwo, 206);
    const b = await bindSensor(odd, 207);
    try {
      await driver.poll();
      expect(a.events).toEqual([]);
      expect(b.events).toEqual([]);
      expect(driver.getState(claimsTwo, "sensor")).toBeNull();
      expect(driver.getState(odd, "sensor")).toBeNull();
    } finally {
      a.stop();
      b.stop();
    }
  });
});


/**
 * Malformed coil (FC01) and discrete-input (FC02) responses (driver master standard DRV-STATE-04:
 * a missing value is never encoded as a definite one). modbus-serial checks the frame length and
 * CRC, then decodes 8 bits for every byte the response's byte-count field claims, without checking
 * that field against the quantity requested. Software evidence only, not hardware.
 */
describe("ModbusProtocolDriver malformed coil and discrete-input responses (raw Modbus TCP responder)", () => {
  /** Coil (FC01) address → response bytes after the function code. */
  const coilReplies = new Map<number, Buffer>();
  /** Discrete-input (FC02) address → response bytes after the function code. */
  const inputReplies = new Map<number, Buffer>();
  let server: Server;
  let driver: ModbusProtocolDriver;

  /** A one-bit FC01/FC02 body: byte count 1, the requested bit in bit 0, `padding` in bits 1–7. */
  const oneBit = (on: boolean, padding = 0): Buffer => Buffer.from([0x01, ((padding << 1) & 0xfe) | (on ? 1 : 0)]);
  /** Byte count 0, padded so the frame is the length a 1-bit reply must have. */
  const EMPTY_BUT_FULL_LENGTH = Buffer.from([0x00, 0x00]);
  /** Byte count 2 in a frame that carries 1 data byte: the decoder would read the CRC as data. */
  const OVER_CLAIMED = Buffer.from([0x02, 0x01]);

  beforeAll(async () => {
    let port: number;
    ({ server, port } = await startRawModbusServer((fc, address) =>
      fc === 1 ? coilReplies.get(address) : fc === 2 ? inputReplies.get(address) : undefined,
    ));
    driver = new ModbusProtocolDriver({ host: "127.0.0.1", port, pollMs: 1_000_000 });
    await driver.connect();
  });
  afterAll(async () => {
    await driver.disconnect();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });

  /** Binds `deviceId` as onoff on coil or discrete input `address` and collects only its state events. */
  async function bindPoint(
    deviceId: DeviceId,
    address: number,
    type: "coil" | "discrete",
  ): Promise<{ events: BackendStateEvent[]; stop: () => void }> {
    await driver.bind({ deviceId, capability: "onoff", address: String(address), config: { type } });
    const events: BackendStateEvent[] = [];
    const stop = driver.onState((e) => {
      if (e.deviceId === deviceId) events.push(e);
    });
    return { events, stop: () => void stop() };
  }

  it("a valid FC01 false is published as observed false, with set padding bits ignored", async () => {
    const relay = "device-raw-coil-false" as DeviceId;
    coilReplies.set(300, oneBit(false, 0x7f)); // all seven padding bits set
    const { events, stop } = await bindPoint(relay, 300, "coil");
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({ provenance: "observed", state: { kind: "onoff", on: false } });
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: false });
    } finally {
      stop();
    }
  });

  it("a valid FC01 true is published as observed true", async () => {
    const relay = "device-raw-coil-true" as DeviceId;
    coilReplies.set(301, oneBit(true));
    const { events, stop } = await bindPoint(relay, 301, "coil");
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({ provenance: "observed", state: { kind: "onoff", on: true } });
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: true });
    } finally {
      stop();
    }
  });

  it("valid FC02 false and true are decoded correctly", async () => {
    const off = "device-raw-input-false" as DeviceId;
    const on = "device-raw-input-true" as DeviceId;
    inputReplies.set(400, oneBit(false));
    inputReplies.set(401, oneBit(true));
    const a = await bindPoint(off, 400, "discrete");
    const b = await bindPoint(on, 401, "discrete");
    try {
      await driver.poll();
      expect(a.events.map((e) => [e.provenance, e.state])).toEqual([["observed", { kind: "onoff", on: false }]]);
      expect(b.events.map((e) => [e.provenance, e.state])).toEqual([["observed", { kind: "onoff", on: true }]]);
      expect(driver.getState(off, "onoff")).toEqual({ kind: "onoff", on: false });
      expect(driver.getState(on, "onoff")).toEqual({ kind: "onoff", on: true });
    } finally {
      a.stop();
      b.stop();
    }
  });

  it("an empty FC01 or FC02 response (byte count 0) publishes no false and stores nothing", async () => {
    const relay = "device-raw-coil-empty" as DeviceId;
    const input = "device-raw-input-empty" as DeviceId;
    coilReplies.set(302, EMPTY_BUT_FULL_LENGTH);
    inputReplies.set(402, EMPTY_BUT_FULL_LENGTH);
    const a = await bindPoint(relay, 302, "coil");
    const b = await bindPoint(input, 402, "discrete");
    try {
      await driver.poll();
      expect(a.events).toEqual([]);
      expect(b.events).toEqual([]);
      expect(driver.getState(relay, "onoff")).toBeNull();
      expect(driver.getState(input, "onoff")).toBeNull();
    } finally {
      a.stop();
      b.stop();
    }
  });

  it("an FC01 or FC02 byte count that does not match the bits requested is rejected", async () => {
    const relay = "device-raw-coil-overclaimed" as DeviceId;
    const input = "device-raw-input-overclaimed" as DeviceId;
    coilReplies.set(303, OVER_CLAIMED);
    inputReplies.set(403, OVER_CLAIMED);
    const a = await bindPoint(relay, 303, "coil");
    const b = await bindPoint(input, 403, "discrete");
    try {
      await driver.poll();
      expect(a.events).toEqual([]);
      expect(b.events).toEqual([]);
      expect(driver.getState(relay, "onoff")).toBeNull();
      expect(driver.getState(input, "onoff")).toBeNull();
    } finally {
      a.stop();
      b.stop();
    }
  });

  it("invalid responses leave the previous valid reading in place without republishing it", async () => {
    const relay = "device-raw-coil-keep" as DeviceId;
    coilReplies.set(304, oneBit(true));
    const { events, stop } = await bindPoint(relay, 304, "coil");
    try {
      await driver.poll();
      expect(events).toHaveLength(1);
      expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: true });

      for (const invalid of [EMPTY_BUT_FULL_LENGTH, OVER_CLAIMED]) {
        coilReplies.set(304, invalid);
        await driver.poll();
        expect(events).toHaveLength(1); // no new event, so no refreshed timestamp either
        expect(driver.getState(relay, "onoff")).toEqual({ kind: "onoff", on: true });
      }
    } finally {
      stop();
    }
  });
});
