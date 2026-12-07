import { type Connector, type ConnectorStatus, type WatchConfig, enabledMappings } from "./watch-core.js";

/** Runs a job again and again with a pause between runs, never overlapping two runs. */
export class PollLoop {
  private readonly work: () => Promise<void>;
  private readonly intervalMs: () => number;
  private timer: NodeJS.Timeout | undefined;
  private running = false;
  private stopped = true;

  constructor(work: () => Promise<void>, intervalMs: () => number) {
    this.work = work;
    this.intervalMs = intervalMs;
  }

  start(): void {
    if (!this.stopped) return;
    this.stopped = false;
    this.schedule(0);
  }

  stop(): void {
    this.stopped = true;
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
  }

  private schedule(delay: number): void {
    if (this.stopped) return;
    this.timer = setTimeout(() => void this.tick(), delay);
  }

  private async tick(): Promise<void> {
    if (this.running || this.stopped) return;
    this.running = true;
    await this.work().catch(() => undefined);
    this.running = false;
    this.schedule(this.intervalMs());
  }
}

export interface ListenerManagerDeps {
  connectors: Connector[];
  notifyStatus: (statuses: ConnectorStatus[]) => void;
}

/**
 * Starts a connector only when it has an enabled mapping, listeners are not paused, and the watch model has a key.
 * Anything else stops it, so an empty list means silence.
 */
export class ListenerManager {
  private readonly connectors: Connector[];
  private readonly notifyStatus: (statuses: ConnectorStatus[]) => void;
  private readonly running = new Set<string>();

  constructor(deps: ListenerManagerDeps) {
    this.connectors = deps.connectors;
    this.notifyStatus = deps.notifyStatus;
  }

  /** Brings every connector in line with the configuration. */
  async apply(config: WatchConfig): Promise<void> {
    const hasKey = config.model.apiKey.trim().length > 0;
    for (const connector of this.connectors) {
      const wanted = !config.paused && hasKey && enabledMappings(config, connector.name).length > 0;
      const active = this.running.has(connector.name);
      try {
        if (wanted && !active) {
          this.running.add(connector.name);
          await connector.start(config);
        } else if (wanted && active) {
          await connector.update(config);
        } else if (!wanted && active) {
          this.running.delete(connector.name);
          await connector.stop();
        }
      } catch {
        this.running.delete(connector.name);
      }
    }
    this.notifyStatus(this.statuses());
  }

  isRunning(name: string): boolean {
    return this.running.has(name);
  }

  statuses(): ConnectorStatus[] {
    return this.connectors.map((connector) => connector.status());
  }

  async stopAll(): Promise<void> {
    for (const connector of this.connectors) {
      if (this.running.has(connector.name)) await connector.stop();
    }
    this.running.clear();
    this.notifyStatus(this.statuses());
  }
}
