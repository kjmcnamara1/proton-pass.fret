# coccinel-proton-pass

Keyboard-driven [Proton Pass](https://proton.me/pass) integration for Coccinel, backed by the official [`pass-cli`](https://protonpass.github.io/pass-cli/).

It gives you login autofill, 2FA/TOTP codes, credit card & address autofill, password generation, and full-vault search without touching the mouse. Decrypted secrets stay in memory only and are never written to disk; clipboard copies auto-clear after 45 seconds if unchanged.

## Prerequisites

1. Install and log in to `pass-cli` once in a terminal:
   ```sh
   pass-cli login
   ```
2. Optional: `wl-clipboard` (Wayland) or `xclip` (X11) for copying secrets from search or 2FA fallback.

## Install in Coccinel

Add this repo as a plugin (or symlink it into `~/.config/coccinel/plugins/proton-pass`) and call `setup()` in `~/.config/coccinel/config.lua`:

```lua
require("proton-pass").setup({
  -- command = "pass-cli",
  -- auto_fill_single = true,
  -- clear_clipboard_ms = 45000,
  -- keys = false, -- disable default keymaps
})
```

## Keybindings & Commands

| Key | Command | Action |
|---|---|---|
| `gpp` | `:pass-fill` | Fill matched login for the current site (auto-fills if 1 match, picker otherwise) |
| `gp/` | `:pass-search [words]` | Search all vaults (logins, cards, addresses, notes, aliases); fill, type, copy, or open URL |
| `gpt` | `:pass-totp` | Fill 2FA/TOTP code into focused or OTP field (falls back to clipboard copy) |
| `gpc` | `:pass-card` | Pick and autofill a credit card (or type a chosen field if no empty inputs are found) |
| `gpa` | `:pass-address` | Pick and autofill an identity/address |
| `gpu` | `:pass-username` | Type matched username into the focused field |
| `gpw` | `:pass-password` | Type matched password into the focused field |
| `gpn` | `:pass-generate [len]` | Generate a random password via `pass-cli`, copy it, and type it |
| `gps` | `:pass-sync` | Refresh the in-memory metadata index (no secrets fetched) |

`pick` overlays display `1`–`9` and `a`–`z` instant shortcut keys, so every flow is 100% keyboard-driven.

### How autofill works

- Uses Coccinel's `rt.page.eval` (wired over Ladybird's DevTools protocol without opening the inspector panel) with native `HTMLInputElement`/`HTMLSelectElement` value setters so React/Vue controlled inputs update properly.
- Login autofill falls back automatically to `rt.page.fill_login` (Ladybird's accessibility tree) if no DOM input matches.
- Credit cards and addresses match `autocomplete` attributes first, then `name`/`id`/`placeholder`/`aria-label`/label text, and only fill empty fields (plus `<select>` dropdowns).

## Optional Companion MV3 Extension & Native Host

- `extension/` provides an MV3 companion (`manifest.json`, `background.js`, `relay.js`, `content.js`) that runs a `MAIN`-world script at `document_start` across all frames to hook `navigator.credentials.create`/`get` (WebAuthn/passkeys) and apply iframe-aware autofill.
- `native-host/coccinel_pass_host.py` bridges WebExtension native messaging (`com.coccinel.proton_pass`) to `pass-cli`.
- **Passkeys caveat:** `pass-cli` does not currently expose raw private-key signing for passkeys, so the host cleanly responds with `{ ok: false, fallback: true }` and lets the browser's built-in WebAuthn proceed.
- To enable the companion extension, point `extensions.paths` in Coccinel settings at `extension/` and install `native-host/com.coccinel.proton_pass.json.template` (with absolute path and extension ID) into your native messaging hosts directory.

## Tests

```sh
lua test/test_plugin.lua
python3 test/test_native_host.py
```
