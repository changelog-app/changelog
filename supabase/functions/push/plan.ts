export const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

export interface PushEvent {
  type: string;
  id?: unknown;
  start?: unknown;
  entry?: unknown;
  stop?: unknown;
  replacement?: { kind?: unknown } | null;
}

// Undo references the stop, not the session root.
export function activityRoot(event: PushEvent, target?: PushEvent) {
  const root = event.type === "nursingStart"
    ? event.id
    : event.type === "nursingStop"
    ? event.start
    : event.type === "correction"
    ? event.entry
    : event.type === "stopUndone" && target?.type === "nursingStop"
    ? target.start
    : undefined;
  return typeof root === "string" && uuid.test(root)
    ? root.toLowerCase()
    : undefined;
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
