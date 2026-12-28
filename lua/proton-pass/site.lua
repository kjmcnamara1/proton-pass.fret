-- Host extraction, domain/subdomain matching, ranking, and utility helpers.
local M = {}

function M.lines(text)
  local out = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = line:match("^%s*(.-)%s*$")
    if trimmed ~= "" then
      out[#out + 1] = trimmed
    end
  end
  return out
end

function M.host(url)
  if type(url) ~= "string" then
    return nil
  end
  local trimmed = url:match("^%s*(.-)%s*$")
  if trimmed == "" then
    return nil
  end
  local after_scheme = trimmed:match("^[%a][%w+.-]*://([^/?#]+)") or trimmed:match("^([^/?#]+)")
  if not after_scheme or after_scheme == "" then
    return nil
  end
  -- Strip userinfo (user:pass@host).
  local authority = after_scheme:match("@(.+)$") or after_scheme
  -- Keep IPv6 bracketed hosts; strip :port otherwise.
  local h
  if authority:sub(1, 1) == "[" then
    h = authority:match("^(%[[^%]]+%])")
  else
    h = authority:match("^([^:]+)")
  end
  if not h or h == "" then
    return nil
  end
  h = h:lower():gsub("^www%.", "")
  if not h:find(".", 1, true) and h ~= "localhost" and h:sub(1, 1) ~= "[" then
    return nil
  end
  return h
end

function M.base_domain(h)
  if not h then
    return nil
  end
  if h == "localhost" or h:sub(1, 1) == "[" or h:match("^%d+%.%d+%.%d+%.%d+$") then
    return h
  end
  local labels = {}
  for label in h:gmatch("[^%.]+") do
    labels[#labels + 1] = label
  end
  if #labels <= 2 then
    return h
  end
  return labels[#labels - 1] .. "." .. labels[#labels]
end

-- Match score between a saved URL/title string and a page host:
-- 3 = exact host match, 2 = subdomain / parent host match, 1 = same base domain, 0 = no match.
function M.match_score(candidate, target_host)
  local target = M.host(target_host) or (type(target_host) == "string" and target_host:lower():gsub("^www%.", ""))
  if not target or target == "" or type(candidate) ~= "string" then
    return 0
  end
  local cand = M.host(candidate)
  if cand then
    if cand == target then
      return 3
    end
    if target:sub(-(#cand + 1)) == "." .. cand or cand:sub(-(#target + 1)) == "." .. target then
      return 2
    end
    local cd = M.base_domain(cand)
    local td = M.base_domain(target)
    if cd and td and cd == td then
      return 1
    end
    return 0
  end
  -- Fallback: plain title matching against host's primary label (e.g. "GitHub" on github.com).
  local lower_cand = candidate:lower():gsub("[^%w]", "")
  local primary = target:match("^([^%.]+)") or target
  if #primary >= 3 and lower_cand ~= "" and (lower_cand == primary or lower_cand:find(primary, 1, true)) then
    return 1
  end
  return 0
end

function M.best_score(candidates, target_host)
  local best = 0
  for _, c in ipairs(candidates or {}) do
    local s = M.match_score(c, target_host)
    if s > best then
      best = s
    end
  end
  return best
end

function M.any_matches(candidates, target_host)
  return M.best_score(candidates, target_host) > 0
end

-- Runs async `fn(item, done)` for each element of `list`, calling `finish(results)` once all finish.
-- Results that pass `nil` to `done` are omitted.
function M.each(list, fn, finish, progress)
  local total = #list
  if total == 0 then
    finish({})
    return
  end
  local done_count = 0
  local results = {}
  for i, item in ipairs(list) do
    fn(item, function(val)
      done_count = done_count + 1
      if val ~= nil then
        results[#results + 1] = val
      end
      if progress then
        progress(done_count, total)
      end
      if done_count == total then
        finish(results)
      end
    end, i)
  end
end

return M
