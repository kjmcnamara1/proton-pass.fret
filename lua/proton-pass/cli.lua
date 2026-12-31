-- Running pass-cli: JSON answers, clean error messages, vault/item listing, TOTP, and password generation.
local site = require("proton-pass.site")

local M = {}

local function reason(stderr)
  local first
  for _, line in ipairs(site.lines((stderr or ""):gsub("\27%[[%d;]*m", ""))) do
    first = first or line
    local err = line:match("^Error:%s*(.+)$")
    if err then
      if err:find("authenticated") or err:find("not logged in") then
        return "not logged in; run `pass-cli login` in a terminal"
      end
      return err
    end
  end
  return first
end

-- Runs `cmd` with `args`; calls `done(decoded_json)` on success, `failed(message)` otherwise.
function M.run(cmd, args, done, failed)
  local argv = { cmd }
  for _, a in ipairs(args) do
    argv[#argv + 1] = a
  end
  fret.spawn(argv, { env = { NO_COLOR = "1" } }, function(r)
    if r.error then
      return failed("could not run " .. cmd .. ": " .. r.error)
    end
    if r.code ~= 0 then
      return failed(cmd .. ": " .. (reason(r.stderr) or ("exited with status " .. tostring(r.code))))
    end
    local ok, value = pcall(fret.json.decode, r.stdout)
    if not ok or type(value) ~= "table" then
      return failed(cmd .. " did not return valid JSON")
    end
    done(value)
  end)
end

-- Lists active items of `kind` (or nil for all types) across all readable vaults.
-- Never writes decrypted secrets to disk.
function M.items(cmd, kind, include_secrets, cb, progress)
  progress = progress or function() end
  progress("listing vaults")
  M.run(cmd, { "vault", "list", "--output", "json" }, function(list)
    local vaults = {}
    for _, v in ipairs(type(list.vaults) == "table" and list.vaults or {}) do
      if type(v) == "table" and type(v.share_id) == "string" then
        vaults[#vaults + 1] = v
      end
    end
    local first_err
    progress("reading vaults", 0, #vaults)
    site.each(vaults, function(vault, done)
      local args = { "item", "list", "--share-id", vault.share_id, "--filter-state", "active", "--output", "json" }
      if kind then
        args[#args + 1] = "--filter-type"
        args[#args + 1] = kind
      end
      if include_secrets then
        args[#args + 1] = "--show-secrets"
      end
      M.run(cmd, args, function(answer)
        local list_items = type(answer.items) == "table" and answer.items or {}
        for _, item in ipairs(list_items) do
          if type(item) == "table" and not item.share_id then
            item.share_id = vault.share_id
          end
        end
        done(list_items)
      end, function(err)
        first_err = first_err or err
        done(nil)
      end)
    end, function(per_vault)
      if #vaults > 0 and #per_vault == 0 then
        return cb(nil, first_err or "no readable vaults")
      end
      local items = {}
      for _, found in ipairs(per_vault) do
        for _, item in ipairs(found) do
          items[#items + 1] = item
        end
      end
      cb(items)
    end, function(n, total)
      progress("reading vaults", n, total)
    end)
  end, function(err)
    cb(nil, err)
  end)
end

-- Views one item (with secrets) by `share_id` and `id`.
function M.view(cmd, share_id, item_id, done, failed)
  M.run(cmd, { "item", "view", "--share-id", share_id, "--item-id", item_id, "--output", "json" }, function(answer)
    if type(answer.item) == "table" then
      return done(answer.item)
    end
    done(answer)
  end, failed)
end

-- Extracts `(title, variant_table)` for `variant` ("Login", "CreditCard", "Identity", "Note", "Alias").
function M.content(item, variant)
  local data = type(item) == "table" and item.content
  local inner = type(data) == "table" and data.content
  if type(inner) ~= "table" then
    return nil
  end
  local content = inner[variant]
  if type(content) ~= "table" then
    return nil
  end
  return type(data.title) == "string" and data.title or "Untitled", content
end

-- Detects item variant name and returns `(variant, title, content)`.
function M.inspect_item(item)
  local data = type(item) == "table" and item.content
  local inner = type(data) == "table" and data.content
  local title = type(data) == "table" and type(data.title) == "string" and data.title or "Untitled"
  if type(inner) ~= "table" then
    return "Unknown", title, {}
  end
  for _, variant in ipairs({ "Login", "CreditCard", "Identity", "Note", "Alias", "SshKey", "Wifi", "Custom" }) do
    if type(inner[variant]) == "table" then
      return variant, title, inner[variant]
    end
  end
  return "Unknown", title, {}
end

-- Generates the current TOTP code for an item.
function M.totp(cmd, item, done, failed)
  M.run(cmd, { "item", "totp", "--share-id", item.share_id, "--item-id", item.id, "--output", "json" }, function(answer)
    if type(answer.totp) ~= "string" or answer.totp == "" then
      return failed(cmd .. " returned no 2FA code")
    end
    done(answer.totp)
  end, failed)
end

-- Generates a random password with `length` characters (default 20).
function M.generate_password(cmd, length, done, failed)
  local len = tonumber(length) or 20
  if len < 8 then len = 8 end
  M.run(cmd, {
    "password", "generate", "random",
    "--length", tostring(math.floor(len)),
    "--numbers", "true",
    "--uppercase", "true",
    "--symbols", "true",
    "--output", "json",
  }, function(answer)
    local pw = answer.password or answer.value or answer.result
    if type(pw) ~= "string" or pw == "" then
      return failed(cmd .. " returned no generated password")
    end
    done(pw)
  end, failed)
end

return M
