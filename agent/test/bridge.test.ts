import { PassThrough } from "node:stream";
import { describe, expect, it } from "vitest";
import { BridgeError, NdjsonPeer } from "../src/bridge.js";

function pair(timeoutMs = 1000) {
  const aToB = new PassThrough();
  const bToA = new PassThrough();
  const a = new NdjsonPeer(bToA, aToB, timeoutMs);
  const b = new NdjsonPeer(aToB, bToA, timeoutMs);
  a.start();
  b.start();
  return { a, b };
}

describe("NdjsonPeer", () => {
  it("answers a request in both directions", async () => {
    const { a, b } = pair();
    a.handle("echo", (params) => ({ got: params }));
    b.handle("double", (params) => (params as { n: number }).n * 2);
    expect(await b.request("echo", { x: 1 })).toEqual({ got: { x: 1 } });
    expect(await a.request("double", { n: 21 })).toBe(42);
  });

  it("returns handler failures as bridge errors", async () => {
    const { a, b } = pair();
    a.handle("boom", () => {
      throw new Error("not allowed");
    });
    await expect(b.request("boom")).rejects.toThrow("not allowed");
    await expect(b.request("missing")).rejects.toBeInstanceOf(BridgeError);
  });

  it("delivers notifications without a response", async () => {
    const { a, b } = pair();
    const received = new Promise((resolve) => a.onNotification("event", resolve));
    b.notify("event", { k: "v" });
    expect(await received).toEqual({ k: "v" });
  });

  it("ignores lines that are not JSON", async () => {
    const input = new PassThrough();
    const output = new PassThrough();
    const peer = new NdjsonPeer(input, output);
    peer.handle("ping", () => "pong");
    peer.start();
    input.write("garbage\n\n");
    input.write(`${JSON.stringify({ id: 7, method: "ping" })}\n`);
    const line = await new Promise<string>((resolve) => output.once("data", (chunk: Buffer) => resolve(chunk.toString())));
    expect(JSON.parse(line)).toEqual({ id: 7, result: "pong" });
  });

  it("times out a request that is never answered", async () => {
    const { a, b } = pair(30);
    a.handle("slow", () => new Promise(() => undefined));
    await expect(b.request("slow")).rejects.toThrow("timed out");
  });

  it("fails waiting requests when the channel closes", async () => {
    const { a, b } = pair();
    a.handle("slow", () => new Promise(() => undefined));
    const waiting = b.request("slow");
    b.close();
    await expect(waiting).rejects.toBeInstanceOf(BridgeError);
    await expect(b.request("again")).rejects.toBeInstanceOf(BridgeError);
  });
});
