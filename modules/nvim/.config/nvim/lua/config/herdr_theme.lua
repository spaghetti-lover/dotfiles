-- Follow herdr-app's theme on macOS. Read-only: herdr-app is the only writer.
--
-- herdr-app keeps the theme it shows in files it owns (none of them in this repo):
--   shared.json                 { "layout": "<shown layout>" }
--   layouts/.state/<layout>.json  theme picks: "name" or { light, dark }
--   layouts/<layout>.json       the layout's own root theme
--   settings.json               fallback theme, and "appearance"
--   themes/<name>.json          custom palettes
-- A theme whose name is an installed Neovim colorscheme uses that scheme;
-- otherwise Neovim builds one from the herdr palette with mini.base16.
local M = {}

M.home = vim.env.HERDR_APP_HOME or vim.fn.expand("~/.config/herdr-app")

-- herdr-app's presets have no file on disk; colours copied from herdr-app themes().
-- stylua: ignore
local presets = {
  graphite = { light = false, background = "#17191d", foreground = "#eeeeef", selection = "#394454",
    ansi = { "#45484f", "#dc8c95", "#a6bd91", "#d8be87", "#96b2d7", "#b5a2ce", "#8cbdc3", "#d2d4d9",
             "#818793", "#f0a5ad", "#bad5a2", "#ead2a1", "#b0cbef", "#cbb7e6", "#a4d5db", "#f0f0f2" } },
  ink = { light = false, background = "#111720", foreground = "#eeeeef", selection = "#344861",
    ansi = { "#414b5a", "#e58c9a", "#89c5aa", "#d9be82", "#91b6ee", "#b9a0e2", "#85c4d0", "#cdd6e4",
             "#7f91a7", "#f5a5b2", "#a5dec3", "#edd39c", "#accbfa", "#d0b7f4", "#a0dce5", "#f0f5fc" } },
  moss = { light = false, background = "#151c19", foreground = "#eeeeef", selection = "#354a40",
    ansi = { "#435248", "#df978d", "#a0c4a2", "#d4bc8b", "#99b9cd", "#bba4c8", "#8bbdb5", "#cdd7ce",
             "#82968a", "#f1afa3", "#b8dab9", "#e9d2a5", "#b1d0e2", "#d1bddc", "#a4d6ca", "#eff5ee" } },
  paper = { light = true, background = "#ffffff", foreground = "#1b1b1e", selection = "#cfdcf5",
    ansi = { "#25272c", "#c62a2a", "#1a7f37", "#8f5d00", "#1f62d0", "#7a45c8", "#0f6f74", "#5f6068",
             "#7b7e87", "#d1242f", "#1f883d", "#9a6700", "#0969da", "#8250df", "#1b7c83", "#111214" } },
}

-- herdr theme name -> Neovim colorscheme, where the names differ.
-- Names not listed are tried as-is (all-themes.lua installs the schemes).
local aliases = {
  ["tokyo-night"] = "tokyonight",
  ["rosepine"] = "rose-pine",
}

local function read_json(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil
  end
  local ok_decode, value = pcall(vim.json.decode, table.concat(lines, "\n"))
  return ok_decode and type(value) == "table" and value or nil
end

local function system_dark()
  if vim.fn.executable("defaults") == 0 then
    return true
  end
  local out = vim.fn.system({ "defaults", "read", "-g", "AppleInterfaceStyle" })
  return vim.v.shell_error == 0 and out:match("Dark") ~= nil
end

-- The theme herdr-app shows now: its name and palette (nil when unknown).
function M.current()
  local shared = read_json(M.home .. "/shared.json") or {}
  local layout = type(shared.layout) == "string" and shared.layout or "main"
  local settings = read_json(M.home .. "/settings.json") or {}

  local theme = (read_json(M.home .. "/layouts/.state/" .. layout .. ".json") or {}).theme
    or (read_json(M.home .. "/layouts/" .. layout .. ".json") or {}).theme
    or settings.theme
    or { light = "paper", dark = "graphite" }

  if type(theme) == "table" then
    local dark
    if settings.appearance == "dark" or settings.appearance == "light" then
      dark = settings.appearance == "dark"
    else
      dark = system_dark()
    end
    theme = dark and (theme.dark or "graphite") or (theme.light or "paper")
  end
  if type(theme) ~= "string" then
    return nil
  end

  local palette = read_json(M.home .. "/themes/" .. theme .. ".json") or presets[theme]
  return { name = theme, palette = palette }
end

local function blend(a, b, t)
  local function rgb(hex)
    return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
  end
  local ar, ag, ab = rgb(a)
  local br, bg, bb = rgb(b)
  local function mix(x, y)
    return math.floor(x + (y - x) * t + 0.5)
  end
  return string.format("#%02x%02x%02x", mix(ar, br), mix(ag, bg), mix(ab, bb))
end

local function is_light(hex)
  local r, g, b = tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
  return (0.299 * r + 0.587 * g + 0.114 * b) > 140
end

local function apply_palette(name, p)
  local bg, fg, a = p.background, p.foreground, p.ansi
  vim.o.background = (p.light or is_light(bg)) and "light" or "dark"
  require("mini.base16").setup({
    palette = {
      base00 = bg,
      base01 = blend(bg, fg, 0.08),
      base02 = p.selection or blend(bg, fg, 0.18),
      base03 = a[9],
      base04 = blend(bg, fg, 0.7),
      base05 = fg,
      base06 = fg,
      base07 = a[16],
      base08 = a[2],
      base09 = a[10],
      base0A = a[4],
      base0B = a[3],
      base0C = a[7],
      base0D = a[5],
      base0E = a[6],
      base0F = a[14],
    },
    use_cterm = false,
  })
  for i, color in ipairs(a) do
    vim.g["terminal_color_" .. (i - 1)] = color
  end
  vim.g.colors_name = "herdr-" .. name
end

local function valid_palette(p)
  return type(p) == "table"
    and type(p.background) == "string"
    and type(p.foreground) == "string"
    and type(p.ansi) == "table"
    and #p.ansi == 16
end

local applied

-- Apply herdr-app's theme; returns false when there's nothing to follow.
function M.apply()
  local theme = M.current()
  if not theme then
    return false
  end
  local key = theme.name .. ":" .. vim.inspect(theme.palette)
  if key == applied then
    return true
  end

  local ok = false
  if not presets[theme.name] then
    ok = pcall(vim.cmd.colorscheme, aliases[theme.name] or theme.name)
  end
  if not ok and valid_palette(theme.palette) then
    ok = pcall(apply_palette, theme.name, theme.palette)
  end
  if ok then
    applied = key
  end
  return ok
end

-- Follow later theme changes: watch the files herdr-app writes.
local watching = false
function M.watch()
  if watching then
    return
  end
  watching = true

  local timer = vim.uv.new_timer()
  local function changed()
    timer:stop()
    timer:start(
      150,
      0,
      vim.schedule_wrap(function()
        if M.apply() then
          local transparency = vim.fn.stdpath("config") .. "/plugin/after/transparency.lua"
          if vim.fn.filereadable(transparency) == 1 then
            vim.cmd.source(transparency)
          end
        end
      end)
    )
  end

  for _, dir in ipairs({ M.home, M.home .. "/layouts/.state", M.home .. "/themes" }) do
    if vim.fn.isdirectory(dir) == 1 then
      local handle = vim.uv.new_fs_event()
      handle:start(dir, {}, function(err)
        if not err then
          changed()
        end
      end)
    end
  end
end

return M
