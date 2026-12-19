export const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

export interface PushEvent {
  type: string;
  entry?: unknown;
  stop?: unknown;
  replacement?: { kind?: unknown } | null;
}

export function targetID(event: PushEvent): string | undefined {
  const id = event.type === "correction"
    ? event.entry
    : event.type === "stopUndone"
    ? event.stop
    : undefined;
  return typeof id === "string" && uuid.test(id) ? id : undefined;
}

const widgetTypes = new Set([
  "bottle",
  "diaper",
  "nursingStart",
  "nursingSwitch",
  "nursingStop",
]);
const boundaries = new Set([
  "nursingStart",
  "nursingStop",
  "pumpStart",
  "pumpStop",
]);

// All events wake the other phone. Only feed and diaper changes wake widgets.
export function plan(event: PushEvent, targetType?: string) {
  if (event.type === "stopUndone") {
    return {
      force: targetType === "nursingStop" || targetType === "pumpStop",
      widget: targetType === "nursingStop",
    };
  }
  if (event.type === "correction") {
    const kind = event.replacement?.kind;
    return {
      force: false,
      widget: widgetTypes.has(targetType ?? "") ||
        kind === "bottle" || kind === "nursing" || kind === "diaper",
    };
  }
  return {
    force: boundaries.has(event.type),
    widget: widgetTypes.has(event.type),
  };
}
