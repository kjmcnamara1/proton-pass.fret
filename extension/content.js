// Runs in world: MAIN at document_start across all frames (including payment iframes).
// 1. Intercepts WebAuthn (navigator.credentials.create/get) and bridges requests to the native host.
//    Falls back cleanly to the browser's built-in implementation when the host reports unsupported.
// 2. Exposes a keyboard-triggerable iframe-aware autofill listener.
(() => {
  "use strict";

  const setNativeValue = (el, value) => {
    const proto = Object.getPrototypeOf(el);
    const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
    if (setter) setter.call(el, value);
    else el.value = value;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  };

  const applyCardValues = (values) => {
    const alias = { "street-address": "address-line1", "country-name": "country" };
    const fields = [...document.querySelectorAll("input, select, textarea")].filter(
      (el) => !el.disabled && !el.readOnly && el.getClientRects().length > 0,
    );
    let filled = 0;
    for (const el of fields) {
      const tokens = (el.getAttribute("autocomplete") || "").toLowerCase().split(/\s+/);
      const key = tokens.map((t) => alias[t] || t).find((t) => t in values);
      if (!key || !values[key] || el.value) continue;
      setNativeValue(el, values[key]);
      filled++;
    }
    return filled;
  };

  // Hook WebAuthn if present; falls back transparently when pass-cli does not support passkey signing.
  if (navigator.credentials) {
    const origGet = navigator.credentials.get?.bind(navigator.credentials);
    const origCreate = navigator.credentials.create?.bind(navigator.credentials);

    const requestBridge = (type, publicKey) =>
      new Promise((resolve) => {
        window.postMessage({ source: "coccinel-proton-pass", type, publicKey }, "*");
        const timer = setTimeout(() => resolve({ ok: false, fallback: true }), 1500);
        const onReply = (event) => {
          if (event.data?.source === "coccinel-proton-pass-reply" && event.data?.replyTo === type) {
            clearTimeout(timer);
            window.removeEventListener("message", onReply);
            resolve(event.data.payload || { ok: false, fallback: true });
          }
        };
        window.addEventListener("message", onReply);
      });

    if (origGet) {
      navigator.credentials.get = async function (options) {
        if (options && options.publicKey) {
          const reply = await requestBridge("webauthn_get", options.publicKey);
          if (reply.ok && reply.credential) return reply.credential;
        }
        return origGet(options);
      };
    }

    if (origCreate) {
      navigator.credentials.create = async function (options) {
        if (options && options.publicKey) {
          const reply = await requestBridge("webauthn_create", options.publicKey);
          if (reply.ok && reply.credential) return reply.credential;
        }
        return origCreate(options);
      };
    }
  }

  window.addEventListener("message", (event) => {
    if (event.source === window && event.data?.source === "coccinel-proton-pass-fill" && event.data.values) {
      applyCardValues(event.data.values);
    }
  });

  window.__coccinelProtonPassFillCard = applyCardValues;
})();
