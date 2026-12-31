-- Clipboard helper using wl-copy (Wayland) or xclip (X11), clearing secrets after a timeout.
local M = {}

M.CLEAR_AFTER_MS = 45000

local function tool()
  if fret.which("wl-copy") and fret.which("wl-paste") then
    return { copy = { "wl-copy" }, paste = { "wl-paste", "--no-newline" }, clear = { "wl-copy", "--clear" } }
  end
  if fret.which("xclip") then
    local copy = { "xclip", "-selection", "clipboard" }
    return { copy = copy, paste = { "xclip", "-selection", "clipboard", "-o" }, clear = copy }
  end
  return nil
end

function M.copy(text, clear_after_ms, done, failed)
  local t = tool()
  if not t then
    return failed("no clipboard tool found; install wl-clipboard (Wayland) or xclip (X11)")
  end
  local delay = tonumber(clear_after_ms) or M.CLEAR_AFTER_MS
  fret.spawn(t.copy, { stdin = text }, function(r)
    if r.error or r.code ~= 0 then
      return failed("could not copy: " .. (r.error or r.stderr or ("status " .. tostring(r.code))))
    end
    done()
    if delay > 0 then
      fret.defer(delay, function()
        fret.spawn(t.paste, function(p)
          if p.code == 0 and p.stdout == text then
            fret.spawn(t.clear, { stdin = "" }, function() end)
          end
        end)
      end)
    end
  end)
end

return M
