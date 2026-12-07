import { type AuthenticationCreds, type AuthenticationState, BufferJSON, initAuthCreds, proto } from "@whiskeysockets/baileys";
import type { Bridge } from "../bridge.js";

type KeyTable = Record<string, Record<string, unknown>>;

export interface BridgeAuthState {
  state: AuthenticationState;
  hasLogin: boolean;
  persist(): Promise<void>;
  flush(): Promise<void>;
  clear(): Promise<void>;
}

interface StoredAuth {
  creds: AuthenticationCreds;
  keys: KeyTable;
}

/**
 * Keeps the WhatsApp login in the app's Keychain through the bridge instead of in files.
 * The whole login is one JSON value, written a moment after any change.
 */
export async function loadBridgeAuthState(bridge: Bridge, debounceMs = 250): Promise<BridgeAuthState> {
  const stored = await bridge.request<{ value: string | null }>("whatsapp.auth.get");
  let parsed: StoredAuth | undefined;
  if (stored.value) {
    try {
      parsed = JSON.parse(stored.value, BufferJSON.reviver) as StoredAuth;
    } catch {
      parsed = undefined;
    }
  }
  const creds = parsed?.creds ?? initAuthCreds();
  const keys: KeyTable = parsed?.keys ?? {};
  let timer: NodeJS.Timeout | undefined;
  let dirty = false;
  let discarded = false;
  let chain: Promise<void> = Promise.resolve();
  let waiters: Array<() => void> = [];

  const writeIfDirty = (): Promise<void> => {
    chain = chain
      .catch(() => undefined)
      .then(async () => {
        if (discarded || !dirty) return;
        dirty = false;
        const value = JSON.stringify({ creds, keys }, BufferJSON.replacer);
        try {
          await bridge.request("whatsapp.auth.set", { value });
        } catch (error) {
          dirty = true;
          throw error;
        }
      });
    return chain;
  };

  const settle = (): void => {
    const done = waiters;
    waiters = [];
    for (const resolve of done) resolve();
  };

  const persist = (): Promise<void> => {
    dirty = true;
    const waiting = new Promise<void>((resolve) => waiters.push(resolve));
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => {
      timer = undefined;
      writeIfDirty().then(settle, settle);
    }, debounceMs);
    return waiting;
  };

  const flush = async (): Promise<void> => {
    if (timer) clearTimeout(timer);
    timer = undefined;
    try {
      await writeIfDirty();
    } finally {
      settle();
    }
  };

  const state: AuthenticationState = {
    creds,
    keys: {
      get: async (type, ids) => {
        const result: Record<string, unknown> = {};
        for (const id of ids) {
          let value = keys[type]?.[id] as unknown;
          if (type === "app-state-sync-key" && value) {
            value = proto.Message.AppStateSyncKeyData.fromObject(value as object);
          }
          result[id] = value;
        }
        return result as never;
      },
      set: async (data) => {
        for (const category of Object.keys(data)) {
          const table = (keys[category] ??= {});
          const entries = data[category as keyof typeof data] ?? {};
          for (const id of Object.keys(entries)) {
            const value = (entries as Record<string, unknown>)[id];
            if (value) table[id] = value;
            else delete table[id];
          }
        }
        void persist();
      },
    },
  };

  return {
    state,
    hasLogin: Boolean(creds.registered),
    persist,
    flush,
    clear: async () => {
      if (timer) clearTimeout(timer);
      timer = undefined;
      discarded = true;
      dirty = false;
      await chain.catch(() => undefined);
      await bridge.request("whatsapp.auth.set", { value: "" });
      settle();
    },
  };
}
