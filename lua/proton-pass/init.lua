-- Keyboard-driven Proton Pass plugin for Fret, backed by `pass-cli`.
-- Supports logins, 2FA/TOTP, credit cards, identities/addresses, full vault search,
-- single-field typing (username/password), and password generation.
-- Decrypted secrets stay in memory only and are never written to disk.
local site = require("proton-pass.site")
local cli = require("proton-pass.cli")
local clipboard = require("proton-pass.clipboard")
local forms = require("proton-pass.forms")

local M = {}

local DEFAULT_KEYS = {
  fill = "gpp",
  search = "gp/",
  totp = "gpt",
  card = "gpc",
  address = "gpa",
  username = "gpu",
  password = "gpw",
  generate = "gpn",
  sync = "gps",
}

local state = {
  config = {},
  -- Cached metadata index (titles, ids, share_ids, types, usernames/emails, urls — no passwords).
  index = nil,
}

local function cmd_name()
  return state.config.command or "pass-cli"
end

local function clear_ms()
  return tonumber(state.config.clear_clipboard_ms) or clipboard.CLEAR_AFTER_MS
end

local function say(message)
  fret.notify("proton-pass: " .. message)
end

local function fail(message)
  fret.notify("proton-pass: " .. message, "error")
end

local function copy_secret(text, what)
  local ms = clear_ms()
  clipboard.copy(text, ms, function()
    if ms > 0 then
      say(("copied %s; clears in %ds"):format(what, math.floor(ms / 1000)))
    else
      say(("copied %s"):format(what))
    end
  end, fail)
end

local function pick(items, prompt, format, cb, auto_single)
  if #items == 0 then
    return
  end
  if auto_single and #items == 1 then
    return cb(items[1])
  end
  local shown = {}
  for i = 1, math.min(#items, 35) do
    shown[i] = items[i]
  end
  fret.ui.select(shown, { prompt = prompt, format = format }, function(choice)
    if choice then
      cb(choice)
    end
  end)
end

local function login_of(item)
  local title, login = cli.content(item, "Login")
  if not login then
    return nil
  end
  local user = login.username
  if type(user) ~= "string" or user == "" then
    user = type(login.email) == "string" and login.email or ""
  end
  local urls = type(login.urls) == "table" and login.urls or {}
  local saved = { title }
  for _, u in ipairs(urls) do
    saved[#saved + 1] = u
  end
  local password = type(login.password) == "string" and login.password or ""
  return {
    title = title,
    username = user,
    password = password,
    urls = urls,
    saved = saved,
    totp = type(login.totp_uri) == "string" and login.totp_uri ~= "",
    item = item,
  }
end

local function login_label(login)
  if login.username ~= "" then
    return login.title .. " (" .. login.username .. ")"
  end
  return login.title
end

local function fetch_logins(cb, progress)
  cli.items(cmd_name(), "login", true, function(items, err)
    if not items then
      return cb(nil, err)
    end
    local logins = {}
    for _, item in ipairs(items) do
      local login = login_of(item)
      if login and login.password ~= "" then
        logins[#logins + 1] = login
      end
    end
    cb(logins)
  end, progress)
end

local function matched_logins(logins, host)
  local scored = {}
  for _, login in ipairs(logins) do
    local score = site.best_score(login.saved, host)
    if score > 0 then
      scored[#scored + 1] = { login = login, score = score }
    end
  end
  table.sort(scored, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    return a.login.title:lower() < b.login.title:lower()
  end)
  local out = {}
  for i, entry in ipairs(scored) do
    out[i] = entry.login
  end
  return out
end

local function index_entry(item)
  local variant, title, content = cli.inspect_item(item)
  local detail = ""
  local urls = {}
  if variant == "Login" then
    local user = type(content.username) == "string" and content.username or ""
    if user == "" and type(content.email) == "string" then
      user = content.email
    end
    detail = user
    if type(content.urls) == "table" then
      urls = content.urls
    end
  elseif variant == "CreditCard" then
    local last4 = type(content.number) == "string" and content.number:gsub("%s", ""):match("(%d%d%d%d)$")
    detail = last4 and ("…" .. last4) or "card"
  elseif variant == "Identity" then
    detail = type(content.email) == "string" and content.email or "identity"
  elseif variant == "Alias" then
    detail = type(item.alias_email) == "string" and item.alias_email or "alias"
  elseif variant == "Note" then
    detail = "note"
  end
  return {
    id = item.id,
    share_id = item.share_id,
    variant = variant,
    title = title,
    detail = detail,
    urls = urls,
  }
end

local function entry_label(entry)
  local tag = ({
    Login = "login",
    CreditCard = "card",
    Identity = "addr",
    Alias = "alias",
    Note = "note",
  })[entry.variant] or entry.variant:lower()
  if entry.detail ~= "" then
    return ("[%s] %s (%s)"):format(tag, entry.title, entry.detail)
  end
  return ("[%s] %s"):format(tag, entry.title)
end

local function entry_matches(entry, query)
  local hay = (entry.variant .. " " .. entry.title .. " " .. entry.detail .. " " .. table.concat(entry.urls, " ")):lower()
  for word in query:lower():gmatch("%S+") do
    if not hay:find(word, 1, true) then
      return false
    end
  end
  return true
end

-- Refreshes the in-memory metadata index (never requests --show-secrets).
function M.sync(cb)
  cli.items(cmd_name(), nil, false, function(items, err)
    if not items then
      if cb then cb(nil, err) end
      return fail(err)
    end
    local idx = {}
    for _, item in ipairs(items) do
      idx[#idx + 1] = index_entry(item)
    end
    table.sort(idx, function(a, b)
      return a.title:lower() < b.title:lower()
    end)
    state.index = idx
    if cb then
      cb(idx)
    else
      say(("synced %d item%s"):format(#idx, #idx == 1 and "" or "s"))
    end
  end)
end

-- Fills a matched login for the current site.
function M.fill()
  local url = fret.url()
  local host = site.host(url)
  if not host then
    return fail("this page has no host to match logins against")
  end
  fetch_logins(function(all, err)
    if not all then
      return fail(err)
    end
    if site.host(fret.url()) ~= host then
      return
    end
    local found = matched_logins(all, host)
    if #found == 0 then
      return fail("no login matched " .. host)
    end
    local auto_single = state.config.auto_fill_single ~= false
    pick(found, "Proton Pass: " .. host, login_label, function(login)
      if site.host(fret.url()) ~= host then
        return fail("tab left " .. host .. "; cancelled fill")
      end
      forms.fill_login(login.username, login.password, false, function(count)
        if type(count) == "number" and count > 0 then
          say(("filled login for %s"):format(login.title))
        elseif count == nil then
          say(("filled login for %s via accessibility tree"):format(login.title))
        else
          fail("no login input found on this page")
        end
      end)
    end, auto_single)
  end)
end

-- Types only the username or password for the current site into the focused input.
function M.type_field(which)
  local host = site.host(fret.url())
  if not host then
    return fail("this page has no host to match logins against")
  end
  fetch_logins(function(all, err)
    if not all then
      return fail(err)
    end
    local found = matched_logins(all, host)
    if #found == 0 then
      return fail("no login matched " .. host)
    end
    pick(found, ("Type %s for %s"):format(which, host), login_label, function(login)
      local value = which == "username" and login.username or login.password
      if not value or value == "" then
        return fail(login.title .. " has no " .. which)
      end
      fret.page.type(value)
      say(("typed %s"):format(which))
    end, true)
  end)
end

-- Fills the current site's 2FA/TOTP code into the focused or OTP input, or copies it.
function M.totp()
  local host = site.host(fret.url())
  if not host then
    return fail("this page has no host to find a 2FA code for")
  end
  fetch_logins(function(all, err)
    if not all then
      return fail(err)
    end
    if site.host(fret.url()) ~= host then
      return
    end
    local found = {}
    for _, login in ipairs(matched_logins(all, host)) do
      if login.totp then
        found[#found + 1] = login
      end
    end
    if #found == 0 then
      return fail("no login with 2FA code for " .. host)
    end
    pick(found, "2FA code for " .. host, login_label, function(login)
      cli.totp(cmd_name(), login.item, function(code)
        if site.host(fret.url()) ~= host then
          return fail("tab left " .. host .. "; cancelled 2FA fill")
        end
        forms.fill_totp(code, function(filled)
          if filled then
            say("filled 2FA code")
          else
            copy_secret(code, "2FA code")
          end
        end)
      end, fail)
    end, true)
  end)
end

-- Fills a credit card or identity/address (`kind` = "card" | "identity").
function M.fill_kind(kind)
  local what = kind == "card" and "card" or "address"
  forms.entries(cmd_name(), kind, function(entries, err)
    if not entries then
      return fail(err)
    end
    if #entries == 0 then
      return fail("no " .. what .. " saved in Proton Pass")
    end
    pick(entries, "Fill " .. what, function(e) return e.label end, function(entry)
      forms.fill(kind, entry.values, function(count)
        if count == 0 then
          -- Offer field-by-field keyboard typing/copying when no matching empty inputs are detected.
          local field_items = {}
          for k, v in pairs(entry.values) do
            if v ~= "" then
              field_items[#field_items + 1] = { key = k, value = v }
            end
          end
          table.sort(field_items, function(a, b) return a.key < b.key end)
          pick(field_items, "No empty fields — type/copy field:", function(f) return f.key end, function(f)
            fret.page.type(f.value)
            say("typed " .. f.key)
          end, false)
        else
          say(("filled %d %s field%s"):format(count, what, count == 1 and "" or "s"))
        end
      end, fail)
    end, false)
  end)
end

local function act_on_item(entry, full_item)
  local variant, title, content = cli.inspect_item(full_item)
  local actions = {}
  local host = site.host(fret.url())

  if variant == "Login" then
    local login = login_of(full_item)
    if login then
      if host and site.any_matches(login.saved, host) then
        actions[#actions + 1] = {
          "Fill login on " .. host,
          function()
            forms.fill_login(login.username, login.password, false, function()
              say("filled login for " .. title)
            end)
          end,
        }
      end
      if login.username ~= "" then
        actions[#actions + 1] = { "Copy username", function() copy_secret(login.username, "username") end }
        actions[#actions + 1] = { "Type username", function() fret.page.type(login.username) end }
      end
      if login.password ~= "" then
        actions[#actions + 1] = { "Copy password", function() copy_secret(login.password, "password") end }
        actions[#actions + 1] = { "Type password", function() fret.page.type(login.password) end }
      end
      if login.totp then
        actions[#actions + 1] = {
          "Copy 2FA code",
          function()
            cli.totp(cmd_name(), full_item, function(code) copy_secret(code, "2FA code") end, fail)
          end,
        }
        actions[#actions + 1] = {
          "Fill 2FA code",
          function()
            cli.totp(cmd_name(), full_item, function(code)
              forms.fill_totp(code, function(ok)
                if ok then say("filled 2FA code") else copy_secret(code, "2FA code") end
              end)
            end, fail)
          end,
        }
      end
      for _, saved in ipairs(login.urls) do
        if site.host(saved) then
          actions[#actions + 1] = { "Open " .. saved, function() fret.open(saved, "tab") end }
          break
        end
      end
    end
  elseif variant == "CreditCard" then
    local vals = forms.card_values(content)
    actions[#actions + 1] = {
      "Fill card form",
      function()
        forms.fill("card", vals, function(count)
          say(("filled %d card field%s"):format(count, count == 1 and "" or "s"))
        end, fail)
      end,
    }
    for _, field in ipairs({ "cc-number", "cc-exp", "cc-csc", "cc-name" }) do
      if vals[field] and vals[field] ~= "" then
        actions[#actions + 1] = { "Copy " .. field, function() copy_secret(vals[field], field) end }
      end
    end
  elseif variant == "Identity" then
    local vals = forms.identity_values(content)
    actions[#actions + 1] = {
      "Fill address form",
      function()
        forms.fill("identity", vals, function(count)
          say(("filled %d address field%s"):format(count, count == 1 and "" or "s"))
        end, fail)
      end,
    }
  elseif variant == "Note" then
    local body = type(full_item.content) == "table" and full_item.content.note or ""
    if type(body) == "string" and body ~= "" then
      actions[#actions + 1] = { "Copy note", function() copy_secret(body, "note") end }
    end
  end

  if #actions == 0 then
    return fail("no actions available for " .. (entry.title or title))
  end
  pick(actions, entry_label(entry), function(a) return a[1] end, function(a) a[2]() end, false)
end

-- Searches all vaults (logins, credit cards, identities, notes, aliases) using keyboard input.
function M.search(query)
  local function filter_and_pick(items, q)
    local found = {}
    for _, entry in ipairs(items) do
      if q == "" or entry_matches(entry, q) then
        found[#found + 1] = entry
      end
    end
    local host = site.host(fret.url())
    table.sort(found, function(a, b)
      if host then
        local sa = site.best_score(a.urls, host)
        local sb = site.best_score(b.urls, host)
        if sa ~= sb then return sa > sb end
      end
      return a.title:lower() < b.title:lower()
    end)
    if #found == 0 then
      return fail("no item matches " .. q)
    end
    if #found > 35 then
      say(("%d items match; showing first 35, narrow your query"):format(#found))
    end
    pick(found, ("Proton Pass: %s"):format(q ~= "" and q or "All"), entry_label, function(entry)
      cli.view(cmd_name(), entry.share_id, entry.id, function(full_item)
        if not full_item.share_id then
          full_item.share_id = entry.share_id
        end
        act_on_item(entry, full_item)
      end, fail)
    end, false)
  end

  local function run(q)
    if state.index then
      return filter_and_pick(state.index, q)
    end
    M.sync(function(idx)
      filter_and_pick(idx, q)
    end)
  end

  if query and query:match("%S") then
    return run(query)
  end
  fret.ui.input({ prompt = "Search Proton Pass" }, function(q)
    if q ~= nil then
      run(q)
    end
  end)
end

-- Generates a random password via `pass-cli`, types it into the focused field, and copies it.
function M.generate(length)
  cli.generate_password(cmd_name(), length, function(pw)
    copy_secret(pw, "generated password")
    if fret.page.type then
      fret.page.type(pw)
    end
  end, fail)
end

function M.setup(opts)
  state.config = opts or {}
  fret.command("pass-fill", M.fill, { desc = "Fill login for the current site from Proton Pass" })
  fret.command("pass-search", function(args) M.search(args) end, { desc = "Search all Proton Pass vaults" })
  fret.command("pass-totp", M.totp, { desc = "Fill (or copy) 2FA/TOTP code for the current site" })
  fret.command("pass-card", function() M.fill_kind("card") end, { desc = "Fill a credit card from Proton Pass" })
  fret.command("pass-address", function() M.fill_kind("identity") end, { desc = "Fill an address from Proton Pass" })
  fret.command("pass-username", function() M.type_field("username") end, { desc = "Type username for the current site" })
  fret.command("pass-password", function() M.type_field("password") end, { desc = "Type password for the current site" })
  fret.command("pass-generate", function(args) M.generate(args) end, { desc = "Generate, copy, and type a password" })
  fret.command("pass-sync", function() M.sync() end, { desc = "Refresh Proton Pass metadata index" })

  local keys = state.config.keys
  if keys == nil then
    keys = DEFAULT_KEYS
  end
  if keys then
    local map = {
      fill = { M.fill, "Fill login for current site" },
      search = { function() M.search() end, "Search Proton Pass vaults" },
      totp = { M.totp, "Fill/copy 2FA code" },
      card = { function() M.fill_kind("card") end, "Fill credit card" },
      address = { function() M.fill_kind("identity") end, "Fill address" },
      username = { function() M.type_field("username") end, "Type username" },
      password = { function() M.type_field("password") end, "Type password" },
      generate = { function() M.generate() end, "Generate password" },
      sync = { function() M.sync() end, "Sync Proton Pass index" },
    }
    for name, lhs in pairs(keys) do
      if map[name] and lhs then
        fret.keymap.set("normal", lhs, map[name][1], { desc = map[name][2] })
      end
    end
  end
end

-- Exposed for unit testing.
M._state = state
M._matched_logins = matched_logins
M._entry_matches = entry_matches
M._entry_label = entry_label

return M
