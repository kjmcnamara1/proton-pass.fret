-- DOM autofill scripts for logins, TOTP codes, credit cards, and identities/addresses.
-- Uses native HTMLInputElement/HTMLSelectElement value setters so React/Vue controlled inputs update.
local cli = require("proton-pass.cli")

local M = {}

local function text(v)
  return type(v) == "string" and v or ""
end

function M.card_values(card)
  local year, month = text(card.expiration_date):match("^(%d%d%d%d)%-(%d%d)$")
  return {
    ["cc-name"] = text(card.cardholder_name),
    ["cc-number"] = text(card.number):gsub("%s", ""),
    ["cc-csc"] = text(card.verification_number),
    ["cc-exp-month"] = month or "",
    ["cc-exp-year"] = year or "",
    ["cc-exp"] = year and (month .. "/" .. year:sub(3)) or "",
  }
end

function M.identity_values(id)
  local full = text(id.full_name)
  if full == "" then
    local parts = {}
    for _, p in ipairs({ text(id.first_name), text(id.middle_name), text(id.last_name) }) do
      if p ~= "" then parts[#parts + 1] = p end
    end
    full = table.concat(parts, " ")
  end
  return {
    ["name"] = full,
    ["given-name"] = text(id.first_name),
    ["additional-name"] = text(id.middle_name),
    ["family-name"] = text(id.last_name),
    ["email"] = text(id.email),
    ["tel"] = text(id.phone_number),
    ["organization"] = text(id.organization) ~= "" and text(id.organization) or text(id.company),
    ["address-line1"] = text(id.street_address),
    ["address-level2"] = text(id.city),
    ["address-level1"] = text(id.state_or_province),
    ["postal-code"] = text(id.zip_or_postal_code),
    ["country"] = text(id.country_or_region),
  }
end

M.kinds = {
  card = {
    type = "credit-card",
    variant = "CreditCard",
    label = function(title, card)
      local last4 = text(card.number):gsub("%s", ""):match("(%d%d%d%d)$")
      return last4 and (title .. " (…" .. last4 .. ")") or title
    end,
    values = M.card_values,
    patterns = {
      { "cc-name", "card.?holder|name.?on.?card|cc.?name|holder.?name" },
      { "cc-csc", "cvc|cvv|csc|security.?code|card.?code|verification" },
      { "cc-exp-month", "exp.*month|cc.?month|^mm$|month" },
      { "cc-exp-year", "exp.*year|cc.?year|^yy(yy)?$|year" },
      { "cc-exp", "expir|exp.?date|mm.?/.?yy|valid.?thru" },
      { "cc-number", "card.?num|cc.?num|card.?no|credit.?card|debit.?card|^card$" },
    },
  },
  identity = {
    type = "identity",
    variant = "Identity",
    label = function(title, id)
      local city = text(id.city)
      return city ~= "" and (title .. " (" .. city .. ")") or title
    end,
    values = M.identity_values,
    patterns = {
      { "given-name", "first.?name|given.?name|fname|forename" },
      { "additional-name", "middle.?name" },
      { "family-name", "last.?name|family.?name|surname|lname" },
      { "email", "e.?mail" },
      { "tel", "phone|tel|mobile" },
      { "organization", "company|organi[sz]ation|business" },
      { "postal-code", "zip|postal|post.?code" },
      { "country", "country" },
      { "address-level1", "state|province|region" },
      { "address-level2", "city|town|locality|suburb" },
      { "address-line1", "street|address.?(line)?.?1|addr(ess)?$" },
      { "name", "full.?name|^name$|your.?name" },
    },
  },
}

local LOGIN_JS = [[
((username, password, submit) => {
  const isEditable = (el) =>
    el && el.tagName === "INPUT" && !el.disabled && !el.readOnly &&
    !["hidden", "submit", "button", "checkbox", "radio", "file"].includes(el.type) &&
    el.getClientRects().length > 0;
  const set = (el, v) => {
    const proto = Object.getPrototypeOf(el);
    const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
    if (setter) setter.call(el, v); else el.value = v;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  };
  const focused = document.activeElement;
  const root = (focused && focused.form) || document;
  const inputs = [...root.querySelectorAll("input")].filter(isEditable);
  let pw = inputs.find((el) => el.type === "password");
  let user = inputs.find((el) => {
    const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
    return ac.includes("username") || ac.includes("email") || el.type === "email";
  });
  if (!user && pw) {
    const idx = inputs.indexOf(pw);
    for (let i = idx - 1; i >= 0; i--) {
      if (["text", "email", "tel", ""].includes(inputs[i].type)) { user = inputs[i]; break; }
    }
  }
  if (!user && !pw && inputs.length > 0) user = inputs[0];
  let filled = 0;
  if (user && username) { set(user, username); filled++; }
  if (pw && password) { set(pw, password); filled++; }
  if (submit && filled > 0 && (pw?.form || user?.form)) {
    (pw?.form || user?.form).requestSubmit?.();
  }
  return filled;
})(%s, %s, %s)
]]

local TOTP_JS = [[
((code) => {
  const isEditable = (el) =>
    el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA") && !el.disabled && !el.readOnly &&
    !["hidden", "submit", "button", "checkbox", "radio", "file"].includes(el.type);
  const set = (el, v) => {
    const proto = Object.getPrototypeOf(el);
    const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
    if (setter) setter.call(el, v); else el.value = v;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  };
  let target = isEditable(document.activeElement) ? document.activeElement : null;
  if (!target) {
    target = [...document.querySelectorAll("input")].find((el) => {
      if (!isEditable(el) || el.getClientRects().length === 0) return false;
      const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
      const desc = [el.name, el.id, el.placeholder, el.getAttribute("aria-label")].filter(Boolean).join(" ").toLowerCase();
      return ac.includes("one-time-code") || /\b(otp|totp|2fa|mfa|auth.?code|verif.*code|security.?code)\b/.test(desc);
    }) || null;
  }
  if (!target) return false;
  set(target, code);
  return true;
})(%s)
]]

local FILL_JS = [[
((values, patterns) => {
  const alias = { "street-address": "address-line1", "country-name": "country" };
  const focused = document.activeElement;
  const root = (focused && focused.form) || document;
  const fields = [...root.querySelectorAll("input, select, textarea")].filter((el) =>
    !el.disabled && !el.readOnly && !["hidden", "submit", "button", "checkbox", "radio", "file"].includes(el.type) &&
    el.getClientRects().length > 0);
  const describe = (el) => [el.name, el.id, el.placeholder, el.getAttribute("aria-label"),
    ...[...(el.labels || [])].map((l) => l.textContent)].filter(Boolean).join(" ").toLowerCase().trim();
  const keyOf = (el) => {
    for (let token of (el.getAttribute("autocomplete") || "").toLowerCase().split(/\s+/)) {
      token = alias[token] || token;
      if (token in values) return token;
    }
    const words = describe(el);
    if (!words) return null;
    for (const [key, re] of patterns) {
      if (new RegExp(re).test(words) || words.split(/\s+/).some((w) => new RegExp(re).test(w))) return key;
    }
    return null;
  };
  const norm = (s) => String(s).toLowerCase().replace(/[^a-z0-9]/g, "");
  const pickOption = (el, key, v) => {
    const want = norm(v);
    for (const o of el.options) {
      const value = norm(o.value), label = norm(o.textContent);
      if (value === want || label === want) return o.value;
      if ((key === "cc-exp-month" || key === "cc-exp-year") &&
          (Number(o.value) === Number(v) || Number(o.value) === Number(v) % 100 || Number(label) === Number(v) % 100)) return o.value;
      if (want.length > 2 && (label.startsWith(want) || (want.startsWith(label) && label.length > 2))) return o.value;
    }
    return null;
  };
  const set = (el, v) => {
    const proto = Object.getPrototypeOf(el);
    const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
    if (setter) setter.call(el, v); else el.value = v;
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  };
  let filled = 0;
  for (const el of fields) {
    const key = keyOf(el);
    let v = key && values[key];
    if (!v) continue;
    if (el.tagName === "SELECT") {
      v = pickOption(el, key, v);
      if (v === null) continue;
    } else {
      if (el.value) continue;
      if (key === "cc-exp" && (el.maxLength >= 7 || /yyyy/i.test(el.placeholder)) && values["cc-exp-year"]) {
        v = values["cc-exp-month"] + "/" + values["cc-exp-year"];
      }
      if (key === "cc-exp-year" && (el.maxLength === 2 || /^yy$/i.test(el.placeholder))) v = v.slice(-2);
    }
    set(el, v);
    filled++;
  }
  return filled;
})(%s, %s)
]]

function M.login_script(username, password, submit)
  return LOGIN_JS:format(
    fret.json.encode(username or ""),
    fret.json.encode(password or ""),
    submit and "true" or "false"
  )
end

function M.totp_script(code)
  return TOTP_JS:format(fret.json.encode(code or ""))
end

function M.script(kind, values)
  local patterns = {}
  for i, p in ipairs(M.kinds[kind].patterns) do
    patterns[i] = { p[1], p[2] }
  end
  return (FILL_JS:gsub("%%s, %%s", function()
    return fret.json.encode(values) .. ", " .. fret.json.encode(patterns)
  end))
end

function M.fill_login(username, password, submit, done)
  if fret.page.eval then
    local code = M.login_script(username, password, submit)
    fret.page.eval(code, function(count, err)
      if type(count) == "number" and count > 0 then
        return done(count)
      end
      if fret.page.fill_login then
        fret.page.fill_login({ username = username, password = password, submit = submit == true })
        return done(nil, err)
      end
      done(0, err)
    end, { frame = "focused" })
  else
    fret.page.fill_login({ username = username, password = password, submit = submit == true })
    done(nil)
  end
end

function M.fill_totp(code, done)
  if not fret.page.eval then
    return done(false)
  end
  fret.page.eval(M.totp_script(code), function(ok)
    done(ok == true)
  end, { frame = "focused" })
end

function M.entries(cmd, kind, cb)
  local k = M.kinds[kind]
  cli.items(cmd, k.type, true, function(items, err)
    if not items then return cb(nil, err) end
    local entries = {}
    for _, item in ipairs(items) do
      local title, content = cli.content(item, k.variant)
      if content then
        entries[#entries + 1] = { label = k.label(title, content), values = k.values(content), raw = content }
      end
    end
    table.sort(entries, function(a, b) return a.label:lower() < b.label:lower() end)
    cb(entries)
  end)
end

function M.fill(kind, values, done, failed)
  if not fret.page.eval then
    return failed("fret.page.eval is unavailable in this browser build")
  end
  local code = M.script(kind, values)
  fret.page.eval(code, function(count, err)
    if count ~= nil then return done(count) end
    fret.page.eval(code, function(n, err2)
      if n ~= nil then return done(n) end
      failed(err2 or err or "could not reach the page")
    end)
  end, { frame = "focused" })
end

return M
