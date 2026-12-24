-- TLA+ through tla2tools.jar, which modules/tla/install.sh downloads.
local M = {}

local jar = vim.fn.expand("~/.local/share/tla/tla2tools.jar")
local pcal_ns = vim.api.nvim_create_namespace("pcal")

-- mise's shim first: nvim's PATH can lack it, and macOS's /usr/bin/java is only a stub that fails.
local function java_bin()
  local shim = vim.fn.expand("~/.local/share/mise/shims/java")
  return vim.fn.executable(shim) == 1 and shim or "java"
end

local function java(...)
  -- SANY unpacks the standard modules into the temp directory, where parallel runs corrupt each other's.
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")
  return { java_bin(), "-XX:+UseParallelGC", "-Djava.io.tmpdir=" .. tmp, "-cp", jar, ... }
end

local function ready()
  local missing = vim.fn.executable(java_bin()) == 0 and "java" or not vim.uv.fs_stat(jar) and jar
  if missing then
    vim.notify(
      ("tla: %s not found, run `make install MODULES=tla` in the dotfiles"):format(missing),
      vim.log.levels.ERROR
    )
  end
  return not missing
end

-- SANY columns are 1-based and inclusive, so an inclusive end is already nvim's exclusive one.
local function diagnostic(message, lnum, col, end_lnum, end_col)
  return {
    lnum = math.max(tonumber(lnum) - 1, 0),
    col = math.max(tonumber(col) - 1, 0),
    end_lnum = end_lnum and tonumber(end_lnum) - 1,
    end_col = end_col and tonumber(end_col),
    message = vim.trim(message),
    severity = vim.diagnostic.severity.ERROR,
  }
end

function M.parse_sany(output, module)
  local found = {}
  local lines = vim.split(output, "\n")
  local file, severity = module, vim.diagnostic.severity.ERROR

  local function add(where, message, ...)
    local item = diagnostic(message, ...)
    if where ~= module then
      item = diagnostic(("in module %s, line %s: %s"):format(where, (...), message), 1, 1)
    end
    item.severity = severity
    -- SANY repeats an imported module's errors.
    if not vim.iter(found):any(function(other)
      return vim.deep_equal(other, item)
    end) then
      table.insert(found, item)
    end
  end

  for i, line in ipairs(lines) do
    file = line:match("^Parsing file .-([^/]+)%.tla") or file
    if line:match("^%*%*%* Warnings:") then
      severity = vim.diagnostic.severity.WARN
    elseif line:match("^%*%*%* %a+") then
      severity = vim.diagnostic.severity.ERROR
    end

    local l1, c1, l2, c2, where = line:match("^line (%d+), col (%d+) to line (%d+), col (%d+) of module ([%w_]+)")
    local lnum, col = line:match("^Encountered .* at line (%d+), column (%d+)")
    if not lnum then
      lnum, col = line:match("[Ll]exical error at line (%d+), column (%d+)")
    end
    if l1 then
      -- The message is the paragraph after the location.
      local message, j = {}, i + 1
      while lines[j] == "" do
        j = j + 1
      end
      while lines[j] and lines[j] ~= "" do
        table.insert(message, lines[j])
        j = j + 1
      end
      add(where, table.concat(message, "\n"), l1, c1, l2, c2)
    elseif lnum then
      local expecting = (lines[i - 1] or ""):match("^Was expecting") and lines[i - 1] .. "\n" or ""
      add(file, expecting .. line, lnum, col)
    elseif line:match("^Cannot find source file for module") then
      add(module, line, 1, 1)
    end
  end
  -- SANY crashes without a location, for example when the module header is missing.
  if #found == 0 and output:find("Fatal errors while parsing", 1, true) then
    add(
      module,
      ("SANY can't parse this file. Does it start with `---- MODULE %s ----` and end with `====`?"):format(module),
      1,
      1
    )
  end
  return found
end

function M.linter()
  local path = vim.api.nvim_buf_get_name(0)
  return {
    name = "sany",
    cmd = java_bin(),
    args = vim.list_slice(java("tla2sany.SANY"), 2),
    cwd = vim.fs.dirname(path), -- where SANY looks for extended modules
    stream = "both",
    ignore_exitcode = true,
    condition = function()
      return vim.fn.executable(java_bin()) == 1 and vim.uv.fs_stat(jar) ~= nil
    end,
    parser = function(output)
      return M.parse_sany(output, vim.fn.fnamemodify(path, ":t:r"))
    end,
  }
end

-- Start a new or empty spec with its module header, like the Toolbox.
function M.new_spec()
  local buf = vim.api.nvim_get_current_buf()
  -- Once loading ends, or nvim marks the buffer unmodified and moves the cursor back to the top.
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable then
      return
    end
    local name = vim.api.nvim_buf_get_name(buf)
    local empty = vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "" })
    if not empty or not name:match("%.tla$") then
      return
    end
    local title = (" MODULE %s "):format(vim.fn.fnamemodify(name, ":t:r"))
    local dashes = math.max(77 - #title, 8)
    local left = math.floor(dashes / 2)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      ("-"):rep(left) .. title .. ("-"):rep(dashes - left),
      "",
      ("="):rep(77),
    })
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      vim.api.nvim_win_set_cursor(win, { 2, 0 })
    end
  end)
end

-- Translate a copy, so pcal leaves no .old file and the result is one undo step.
function M.translate()
  if not ready() then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.fn.search([[--\(fair\s\+\)\?algorithm]], "nw") == 0 then
    vim.notify("No PlusCal algorithm here; plain TLA+ needs no translation", vim.log.levels.WARN, { title = "PlusCal" })
    return
  end
  local tick = vim.b[buf].changedtick
  local dir = vim.fn.tempname()
  local copy = vim.fs.joinpath(dir, vim.fs.basename(vim.api.nvim_buf_get_name(buf)))
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile(vim.api.nvim_buf_get_lines(buf, 0, -1, false), copy)

  vim.system(
    java("pcal.trans", "-nocfg", copy),
    { text = true },
    vim.schedule_wrap(function(result)
      local translated = vim.fn.readfile(copy)
      vim.fn.delete(dir, "rf")
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      vim.diagnostic.reset(pcal_ns, buf)
      if result.code ~= 0 then
        local message = vim.trim(result.stdout .. result.stderr):gsub("^pcal%.trans Version[^\n]*\n%s*", "")
        local lnum, col = message:match("line (%d+), column (%d+)")
        if lnum then
          vim.diagnostic.set(pcal_ns, buf, { diagnostic(message, lnum, col) })
        end
        vim.notify(message, vim.log.levels.ERROR, { title = "PlusCal" })
      elseif vim.b[buf].changedtick ~= tick then
        vim.notify("Buffer changed while translating, try again", vim.log.levels.WARN, { title = "PlusCal" })
      else
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, translated)
        vim.api.nvim_buf_call(buf, function()
          vim.cmd("silent update")
        end)
        vim.notify("Translated", vim.log.levels.INFO, { title = "PlusCal" })
      end
    end)
  )
end

-- The spec and its model, from a buffer of either.
local function paths()
  local root = vim.fn.fnamemodify(require("config.tlc").panel_spec() or vim.fn.expand("%:p"), ":r")
  return root .. ".tla", root .. ".cfg"
end

local function default_config(spec)
  local text = "\n" .. table.concat(vim.fn.readfile(spec), "\n")
  local function defines(name)
    return text:find("\n%s*" .. name .. "%s*==") ~= nil
  end
  local lines = defines("Spec") and { "SPECIFICATION Spec" } or { "INIT Init", "NEXT Next" }
  if defines("TypeOK") then
    table.insert(lines, "INVARIANT TypeOK")
  end
  local needs_values = text:find("\n%s*CONSTANTS?%f[%W]") ~= nil
  if needs_values then
    table.insert(lines, "\\* CONSTANT N = 3")
  end
  return lines, needs_values
end

local config_win ---@type snacks.win?

local function save(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent update")
    end)
  end
end

-- Float over the spec; closing it saves.
function M.toggle_config()
  if config_win and config_win:valid() then
    return config_win:close()
  end
  local spec, cfg = paths()
  save(spec)
  local buf = vim.fn.bufadd(cfg)
  vim.fn.bufload(buf)
  if not vim.uv.fs_stat(cfg) and vim.api.nvim_buf_line_count(buf) == 1 then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, (default_config(spec)))
  end
  config_win = Snacks.win({
    buf = buf,
    position = "float",
    width = 0.5,
    height = 0.4,
    border = "rounded",
    title = (" %s "):format(vim.fs.basename(cfg)),
    footer = " q save and close · \\c check ",
    footer_pos = "right",
    keys = { q = "close", ["<localleader>m"] = "close", ["<localleader>c"] = M.check },
    on_close = function()
      save(cfg)
    end,
  })
end

-- Write a default model if there is none; false when it needs the user to fill in constants.
local function ensure_config(spec, cfg)
  if vim.uv.fs_stat(cfg) then
    return true
  end
  local lines, needs_values = default_config(spec)
  if needs_values then
    vim.notify("Give the constants a value, then check again", vim.log.levels.WARN, { title = "TLC" })
    M.toggle_config()
    return false
  end
  vim.fn.writefile(lines, cfg)
  return true
end

local function checks_deadlock(line)
  return line:match("^%s*CHECK_DEADLOCK%s+(%u+)")
end

-- The Toolbox's "Deadlock" checkbox: flip it in the model and check again.
function M.toggle_deadlock()
  local spec, cfg = paths()
  save(spec)
  save(cfg)
  if not ensure_config(spec, cfg) then
    return
  end
  local lines, value = vim.fn.readfile(cfg), "FALSE"
  local at = #lines + 1
  for i, line in ipairs(lines) do
    local current = checks_deadlock(line)
    if current then
      at, value = i, current == "FALSE" and "TRUE" or "FALSE"
    end
  end
  lines[at] = "CHECK_DEADLOCK " .. value
  vim.fn.writefile(lines, cfg)
  local buf = vim.fn.bufnr(cfg)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent edit!")
    end)
  end
  M.check()
end

function M.check()
  if not ready() then
    return
  end
  local spec, cfg = paths()
  save(spec)
  save(cfg)
  if config_win and config_win:valid() then
    config_win:close()
  end
  if not ensure_config(spec, cfg) then
    return
  end
  -- Keep TLC's states out of the project; TLC refuses to share a directory between runs in the same second.
  local states = vim.fn.tempname()
  vim.fn.mkdir(states, "p")
  require("config.tlc").run(
    spec,
    java("tlc2.TLC", "-tool", "-workers", "auto", "-metadir", states, "-config", cfg, spec),
    M.parse_sany,
    states,
    vim.iter(vim.fn.readfile(cfg)):any(function(line)
      return checks_deadlock(line) == "FALSE"
    end)
  )
end

return M
