-- Pure Lua unit tests for proton-pass.fret (run with: lua test/test_plugin.lua).
package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

local function json_encode(v)
  if type(v) == "string" then
    return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n') .. '"'
  elseif type(v) == "number" or type(v) == "boolean" then
    return tostring(v)
  elseif type(v) == "table" then
    if #v > 0 then
      local out = {}
      for i, item in ipairs(v) do out[i] = json_encode(item) end
      return "[" .. table.concat(out, ",") .. "]"
    else
      local out = {}
      for k, val in pairs(v) do out[#out + 1] = json_encode(tostring(k)) .. ":" .. json_encode(val) end
      return "{" .. table.concat(out, ",") .. "}"
    end
  end
  return "null"
end

-- Stub `fret` runtime for tests, capturing calls and delegating spawn to fake-pass-cli via io.popen.
local notices = {}
local typed = {}
local evals = {}
local commands = {}
local keymaps = {}
local select_queue = {}

_G.fret = {
  url = function() return "https://github.com/login" end,
  notify = function(msg, level) notices[#notices + 1] = { msg = msg, level = level or "info" } end,
  command = function(name, fn) commands[name] = fn end,
  keymap = { set = function(mode, lhs, fn) keymaps[mode .. ":" .. lhs] = fn end },
  which = function(name) return name == "wl-copy" or name == "wl-paste" end,
  defer = function(_, fn) fn() end,
  open = function() end,
  json = {
    encode = json_encode,
    decode = function(text)
      -- Use python3 only inside the test harness to decode real JSON reliably.
      local tmp = os.tmpname()
      local f = assert(io.open(tmp, "w"))
      f:write(text)
      f:close()
      local pipe = assert(io.popen([[python3 -c '
import json, sys
def emit(v):
    if v is None: return "nil"
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return repr(v)
    if isinstance(v, str):
        return "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r") + "\""
    if isinstance(v, list):
        return "{" + ",".join(emit(x) for x in v) + "}"
    if isinstance(v, dict):
        return "{" + ",".join("[" + emit(k) + "]=" + emit(val) for k, val in v.items()) + "}"
print("return " + emit(json.load(open(sys.argv[1]))))
' ]] .. tmp))
      local lua_src = pipe:read("*a")
      pipe:close()
      os.remove(tmp)
      return assert(load(lua_src))()
    end,
  },
  spawn = function(argv, opts, cb)
    if type(opts) == "function" then cb = opts; opts = {} end
    if argv[1] == "wl-copy" then
      return cb({ code = 0, stdout = "", stderr = "" })
    end
    if argv[1] == "wl-paste" then
      return cb({ code = 0, stdout = "different", stderr = "" })
    end
    local escaped = {}
    for i, a in ipairs(argv) do escaped[i] = "'" .. tostring(a):gsub("'", "'\\''") .. "'" end
    local pipe = assert(io.popen(table.concat(escaped, " ") .. " 2>&1"))
    local out = pipe:read("*a")
    local ok, _, code = pipe:close()
    cb({ code = ok and 0 or (code or 1), stdout = out, stderr = ok and "" or out })
  end,
  ui = {
    select = function(items, _, cb)
      local idx = table.remove(select_queue, 1) or 1
      cb(items[idx])
    end,
    input = function(_, cb) cb("github") end,
  },
  page = {
    type = function(text) typed[#typed + 1] = text end,
    eval = function(code, cb)
      evals[#evals + 1] = code
      cb(2)
    end,
    fill_login = function() end,
  },
}

local site = require("proton-pass.site")
local forms = require("proton-pass.forms")
local pp = require("proton-pass")

-- 1. Site host extraction & scoring
assert(site.host("https://www.GitHub.com:8443/login?a=1") == "github.com")
assert(site.host("https://app.example.test/signin") == "app.example.test")
assert(site.host("about:blank") == nil)
assert(site.match_score("https://github.com/login", "github.com") == 3)
assert(site.match_score("https://example.test", "app.example.test") == 2)
assert(site.match_score("https://auth.example.test", "app.example.test") == 1)
assert(site.match_score("https://evil.test", "github.com") == 0)

-- 2. Card & identity normalization
local cv = forms.card_values({
  cardholder_name = "Jane Doe",
  number = "4111 1111 1111 4242",
  verification_number = "123",
  expiration_date = "2030-09",
})
assert(cv["cc-number"] == "4111111111114242")
assert(cv["cc-exp"] == "09/30")
assert(cv["cc-exp-month"] == "09")
assert(cv["cc-exp-year"] == "2030")
assert(cv["cc-csc"] == "123")

local iv = forms.identity_values({
  first_name = "Jane",
  last_name = "Doe",
  city = "Boston",
  zip_or_postal_code = "02101",
})
assert(iv["name"] == "Jane Doe")
assert(iv["address-level2"] == "Boston")
assert(iv["postal-code"] == "02101")

-- 3. Setup registers all commands and default keymaps
pp.setup({ command = "./test/bin/fake-pass-cli" })
for _, name in ipairs({ "pass-fill", "pass-search", "pass-totp", "pass-card", "pass-address", "pass-username", "pass-password", "pass-generate", "pass-sync" }) do
  assert(commands[name], "missing command " .. name)
end
for _, lhs in ipairs({ "gpp", "gp/", "gpt", "gpc", "gpa", "gpu", "gpw", "gpn", "gps" }) do
  assert(keymaps["normal:" .. lhs], "missing keymap " .. lhs)
end

-- 4. Metadata sync never requests secrets and populates index
commands["pass-sync"]()
assert(pp._state.index and #pp._state.index == 4)

-- 5. Fill login uses fret.page.eval with matched GitHub login
commands["pass-fill"]()
assert(#evals == 1 and evals[1]:find("correct%-horse%-battery%-staple"), "login eval did not fill password")

-- 6. TOTP fills via fret.page.eval
commands["pass-totp"]()
assert(#evals == 2 and evals[2]:find("123456"), "totp eval did not fill code")

-- 7. Card autofill runs fill script with card values
commands["pass-card"]()
assert(#evals == 3 and evals[3]:find("4111111111114242"), "card eval did not fill number")

-- 8. Generate password types generated password
commands["pass-generate"]("20")
assert(typed[#typed] == "Generated!Test#Pass2026", "generate did not type password")

-- 9. Username-only typing works
commands["pass-username"]()
assert(typed[#typed] == "octocat", "username typing failed")

-- 10. Search matches by keyword and opens action menu
select_queue = { 1, 2 }
commands["pass-search"]("github")
assert(notices[#notices].msg:find("filled") or notices[#notices].msg:find("copied"), "search action did not run")

print("ALL proton-pass.fret Lua tests passed!")
