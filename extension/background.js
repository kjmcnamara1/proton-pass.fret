// Background service worker bridging the content script and the native host (`pass-cli`).
const HOST_NAME = "com.coccinel.proton_pass";

function askHost(message) {
  return new Promise((resolve) => {
    chrome.runtime.sendNativeMessage(HOST_NAME, message, (response) => {
      if (chrome.runtime.lastError) {
        resolve({ ok: false, error: chrome.runtime.lastError.message });
      } else {
        resolve(response || { ok: false, error: "empty response from native host" });
      }
    });
  });
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || typeof message.type !== "string") return false;
  if (message.type === "webauthn_get" || message.type === "webauthn_create" || message.type === "fill_request") {
    askHost({
      ...message,
      origin: sender.url || "",
    }).then(sendResponse);
    return true;
  }
  return false;
});

chrome.commands.onCommand.addListener(async (command) => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab || !tab.id) return;
  const action = command === "fill-card" ? "card" : "login";
  const response = await askHost({ type: "fill_request", action, origin: tab.url || "" });
  if (response && response.ok) {
    chrome.tabs.sendMessage(tab.id, { type: "apply_fill", action, values: response.values });
  }
});
