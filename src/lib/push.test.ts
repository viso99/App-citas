import { describe, expect, it } from "vitest";
import { base64UrlToBytes, isAllowedPushEndpoint, pushPayload } from "./push";

describe("pushPayload", () => {
  it("no incluye nombres ni texto de mensajes", () => {
    expect(pushPayload("match", "x")).toEqual({
      title: "Zuvi",
      body: "¡Tienes una coincidencia nueva!",
      tag: "match",
      url: "/coincidencias",
    });
    expect(pushPayload("message", "abc").url).toBe("/chat/abc");
    expect(pushPayload("reminder", "abc")).toEqual({
      title: "Zuvi",
      body: "Tienes una conversación esperando.",
      tag: "chat-abc",
      url: "/chat/abc",
    });
  });
});

describe("base64UrlToBytes", () => {
  it("decodifica base64url sin relleno", () => {
    expect(Array.from(base64UrlToBytes("AQID_-8"))).toEqual([1, 2, 3, 255, 239]);
  });
});

describe("isAllowedPushEndpoint", () => {
  it("acepta los servicios de avisos de los navegadores", () => {
    expect(isAllowedPushEndpoint("https://fcm.googleapis.com/fcm/send/abc")).toBe(true);
    expect(isAllowedPushEndpoint("https://updates.push.services.mozilla.com/wpush/v2/abc")).toBe(true);
    expect(isAllowedPushEndpoint("https://web.push.apple.com/abc")).toBe(true);
    expect(isAllowedPushEndpoint("https://wns2-db5p.notify.windows.com/w/?token=abc")).toBe(true);
  });

  it("rechaza cualquier otra web", () => {
    expect(isAllowedPushEndpoint("https://example.com/x")).toBe(false);
    expect(isAllowedPushEndpoint("https://fcm.googleapis.com.example.com/x")).toBe(false);
    expect(isAllowedPushEndpoint("https://evilfcm.googleapis.com.evil/x")).toBe(false);
    expect(isAllowedPushEndpoint("http://fcm.googleapis.com/fcm/send/abc")).toBe(false);
    expect(isAllowedPushEndpoint("https://fcm.googleapis.com:8443/x")).toBe(false);
    expect(isAllowedPushEndpoint("https://user@fcm.googleapis.com/x")).toBe(false);
    expect(isAllowedPushEndpoint("no es una url")).toBe(false);
  });
});
