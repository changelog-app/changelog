import { background, widgets } from "../_shared/apns.ts";

export type Kind = "background" | "widget";

export function payload(kind: Kind, token: string, nowSeconds: number) {
  switch (kind) {
    case "background":
      return background(token, nowSeconds);
    case "widget":
      return widgets(token);
    default:
      throw new Error("Unsupported push kind");
  }
}
