// Isolated-world relay forwarding messages between MAIN-world `content.js` and `background.js`.
(() => {
  "use strict";

  window.addEventListener("message", (event) => {
    if (event.source !== window || event.data?.source !== "coccinel-proton-pass") return;
    const { type, publicKey } = event.data;
    chrome.runtime.sendMessage({ type, publicKey }, (payload) => {
      window.postMessage(
        {
          source: "coccinel-proton-pass-reply",
          replyTo: type,
          payload: payload || { ok: false, fallback: true },
        },
        "*",
      );
    });
  });

  chrome.runtime.onMessage.addListener((message) => {
    if (message?.type === "apply_fill" && message.values) {
      window.postMessage({ source: "coccinel-proton-pass-fill", values: message.values }, "*");
    }
  });
})();
