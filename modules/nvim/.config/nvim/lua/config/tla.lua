-- TLA+ through tla2tools.jar, which modules/tla/install.sh downloads.
local M = {}

local model = require("config.tla_model")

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

  local function add(where, message, lnum, col, ...)
    local item = diagnostic(message, lnum, col, ...)
    if where ~= module then
      item = diagnostic(("in module %s, line %s, col %s: %s"):format(where, lnum, col, message), 1, 1)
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

-- SANY only reads files, so check copies of the spec and of the unsaved modules next to it.
function M.linter()
  local path = vim.api.nvim_buf_get_name(0)
  local folder, dir = vim.fs.dirname(path), vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    local unsaved = vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified and name:match("%.tla$")
    if name == path or (unsaved and vim.fs.dirname(name) == folder) then
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.fn.writefile(lines, vim.fs.joinpath(dir, vim.fs.basename(name)))
    end
  end
  local args = vim.list_slice(java("-DTLA-Library=" .. folder, "tla2sany.SANY", vim.fs.basename(path)), 2)
  return {
    name = "sany",
    cmd = java_bin(),
    args = args,
    append_fname = false,
    cwd = dir,
    stream = "both",
    ignore_exitcode = true,
    condition = function()
      return vim.fn.executable(java_bin()) == 1 and vim.uv.fs_stat(jar) ~= nil
    end,
    parser = function(output)
      vim.fn.delete(dir, "rf")
      return M.parse_sany(output, vim.fn.fnamemodify(path, ":t:r"))
    end,
  }
end

-- nvim-lint runs on save and on leaving insert mode; this adds edits made in normal mode.
function M.lint_on_change(buf)
  local timer
  vim.api.nvim_create_autocmd("TextChanged", {
    group = vim.api.nvim_create_augroup("tla_lint_" .. buf, { clear = true }),
    buffer = buf,
    callback = function()
      if timer then
        timer:stop()
      end
      timer = vim.defer_fn(function()
        if vim.api.nvim_get_current_buf() == buf and vim.fn.mode() == "n" then
          require("lint").try_lint("sany")
        end
      end, 400)
    end,
  })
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
    local dashes = math.max(80 - #title, 8)
    local left = math.floor(dashes / 2)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      ("-"):rep(left) .. title .. ("-"):rep(dashes - left),
      "",
      ("="):rep(80),
    })
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      vim.api.nvim_win_set_cursor(win, { 2, 0 })
    end
  end)
end

function M.pdf()
  if ready() then
    require("config.tla_format").pdf(java)
  end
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
    footer = " q save and close · \\c check · \\i invariants ",
    footer_pos = "right",
    keys = {
      q = "close",
      ["<localleader>m"] = "close",
      ["<localleader>c"] = M.check,
      ["<localleader>i"] = M.invariants,
    },
    on_close = function()
      save(cfg)
      -- The float's keys stay on the buffer, which may be opened in a normal window later.
      pcall(vim.keymap.del, "n", "q", { buffer = buf })
      M.model_keys(buf)
    end,
  })
end

-- Keys for a model opened as a normal file.
function M.model_keys(buf)
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", "<localleader>" .. lhs, rhs, { buffer = buf, desc = desc })
  end
  local tlc = require("config.tlc")
  map("c", M.check, "TLA+ Model Check (TLC)")
  map("m", function()
    vim.cmd.edit(vim.fn.fnameescape((paths())))
  end, "TLA+ Go to Spec")
  map("o", tlc.toggle, "TLA+ Toggle TLC Result")
  map("x", tlc.stop, "TLA+ Stop TLC")
  map("i", M.invariants, "TLA+ What to Check")
  map("e", M.evaluate, "TLA+ Evaluate Expression")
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

local function write_config(cfg, lines)
  vim.fn.writefile(lines, cfg)
  local buf = vim.fn.bufnr(cfg)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent edit!")
    end)
  end
  require("config.tlc").refresh()
end

local function checks_deadlock(line)
  return line:match("^%s*CHECK_DEADLOCK%s+(%u+)")
end

-- TLC checks for deadlock unless the model says otherwise.
local function deadlock_on(lines)
  return not vim.iter(lines):any(function(line)
    return checks_deadlock(line) == "FALSE"
  end)
end

local function flip_deadlock(lines)
  local text, found = "CHECK_DEADLOCK " .. (deadlock_on(lines) and "FALSE" or "TRUE"), false
  for i, line in ipairs(lines) do
    if checks_deadlock(line) then
      lines[i], found = text, true
    end
  end
  if not found then
    table.insert(lines, text)
  end
end

-- What the picker below lists: the deadlock check, the model's formulas, then the spec's definitions that look like
-- invariants.
---@return {text: string, key?: string, new?: string, apply?: fun()}[]
local function formula_items(spec, cfg)
  local lines = vim.fn.readfile(cfg)
  local items, listed = {}, {}
  table.insert(items, {
    key = "CHECK_DEADLOCK",
    text = ("[%s] deadlock"):format(deadlock_on(lines) and "x" or " "),
    apply = function()
      flip_deadlock(lines)
      write_config(cfg, lines)
    end,
  })
  for _, entry in ipairs(model.formulas(lines)) do
    listed[entry.body] = true
    table.insert(items, {
      key = entry.section .. " " .. entry.body,
      text = ("[%s] %s %s"):format(entry.disabled and " " or "x", entry.section:lower(), entry.body),
      apply = function()
        model.toggle(lines, entry)
        write_config(cfg, lines)
      end,
    })
  end
  for _, line in ipairs(vim.fn.readfile(spec)) do
    local name = line:match("^%s*([%w_]+)%s*==")
    if name and not listed[name] and (name == "TypeOK" or name:find("Inv")) then
      listed[name] = true
      table.insert(items, {
        key = "INVARIANT " .. name,
        text = "[ ] invariant " .. name,
        apply = function()
          table.insert(lines, "INVARIANT " .. name)
          write_config(cfg, lines)
        end,
      })
    end
  end
  for _, section in ipairs({ "INVARIANT", "PROPERTY" }) do
    table.insert(items, { text = ("+ new %s…"):format(section:lower()), new = section })
  end
  return items
end

-- The Toolbox's "What to check?": deadlock, invariants and properties.
-- Switching a row only changes the model, and the list stays open.
function M.invariants()
  local spec, cfg = paths()
  save(spec)
  save(cfg)
  if not ensure_config(spec, cfg) then
    return
  end

  local function add(section)
    local prompt = section == "INVARIANT" and "Invariant, e.g. big /= 4" or "Property, e.g. <>(big = 4)"
    vim.ui.input({ prompt = prompt }, function(expr)
      if expr and vim.trim(expr) ~= "" then
        local lines = vim.fn.readfile(cfg)
        table.insert(lines, section .. " " .. vim.trim(expr))
        write_config(cfg, lines)
        vim.schedule(M.invariants)
      end
    end)
  end

  -- Switching on a definition moves it into the model; keep its row where it was.
  local rank, ranks = {}, 0
  local function find()
    local items = formula_items(spec, cfg)
    for i, item in ipairs(items) do
      if item.key and not rank[item.key] then
        ranks = ranks + 1
        rank[item.key] = ranks
      end
      item.order = item.key and rank[item.key] or math.huge
      item.at = i
    end
    table.sort(items, function(a, b)
      if a.order ~= b.order then
        return a.order < b.order
      end
      return a.at < b.at
    end)
    return items
  end

  local keys = {
    ["<Space>"] = "toggle",
    ["<localleader>c"] = "check",
    ["<Esc>"] = { "cancel", mode = { "i", "n" } },
    -- Selecting rows or opening them in a split means nothing here.
    ["<Tab>"] = false,
    ["<S-Tab>"] = false,
    ["<C-s>"] = false,
  }
  Snacks.picker.pick({
    source = "tla_invariants",
    title = "What to check (space toggle · ⏎ check · q close)",
    focus = "list",
    layout = { preset = "select" },
    finder = find,
    format = function(item)
      return { { item.text } }
    end,
    actions = {
      toggle = function(picker, item)
        if not item then
          return
        end
        if item.new then
          picker:close()
          vim.schedule(function()
            add(item.new)
          end)
          return
        end
        item.apply()
        picker.list:set_target()
        picker:find()
      end,
      confirm = function(picker, item)
        -- After a search, back to the list first: only there can a row be switched.
        if vim.fn.mode() == "i" then
          vim.cmd.stopinsert()
          picker:focus("list")
        else
          picker:action(item and item.new and "toggle" or "check")
        end
      end,
      check = function(picker)
        picker:close()
        vim.schedule(M.check)
      end,
    },
    win = { input = { keys = keys }, list = { keys = keys } },
  })
end

-- The Toolbox's "Evaluate Constant Expression", with the model's constants.
local function evaluate(expr)
  if not ready() then
    return
  end
  local spec, cfg = paths()
  save(spec)
  save(cfg)
  local built = model.build(spec, cfg, vim.uv.fs_stat(cfg) and vim.fn.readfile(cfg) or {}, expr)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local cmd = java(
    "-DTLA-Library=" .. vim.fs.dirname(spec),
    "tlc2.TLC",
    "-tool",
    "-metadir",
    dir,
    "-config",
    built:write(dir),
    model.MODULE .. ".tla"
  )
  vim.system(
    cmd,
    { text = true, cwd = dir, timeout = 30000 },
    vim.schedule_wrap(function(result)
      vim.fn.delete(dir, "rf")
      local value = result.stdout:match('\n"nvim%-eval"\n(.-)\n@!@!@')
      if value and not value:find("^@!@!@") then
        vim.notify(value, vim.log.levels.INFO, { title = vim.trim(table.concat(expr, "\n")) })
        return
      end
      local errors = {}
      local parse_failed = result.stdout:find("STARTMSG 3002", 1, true) or not result.stdout:find("STARTMSG %d+:1")
      local found = parse_failed and M.parse_sany(result.stdout, vim.fn.fnamemodify(spec, ":t:r")) or {}
      for _, item in ipairs(found) do
        if item.severity == vim.diagnostic.severity.ERROR then
          table.insert(errors, (item.message:gsub("^in module " .. model.MODULE .. ", line %d+, col %d+: ", "")))
        end
      end
      if #errors == 0 then
        -- Error messages nest, so drop the markers and keep the text from the first error on.
        local failed = false
        for _, line in ipairs(vim.split(result.stdout, "\n")) do
          failed = failed or line:match("^@!@!@STARTMSG %d+:1") ~= nil
          local noise = line:match("^@!@!@") or line:match("^Evaluating assumption") or line:match("^Finished in")
          if failed and not noise and not line:find("of module " .. model.MODULE, 1, true) and line ~= "" then
            table.insert(errors, line)
          end
        end
      end
      local message = #errors > 0 and table.concat(errors, "\n")
        or result.code == 124 and "No result after 30 seconds"
        or result.stdout .. result.stderr
      vim.notify(built:restore(message), vim.log.levels.ERROR, { title = "TLA+ Evaluate" })
    end)
  )
end

function M.evaluate()
  vim.ui.input({ prompt = "Evaluate, e.g. {x \\in 1..5 : x > 2}" }, function(expr)
    if expr and vim.trim(expr) ~= "" then
      evaluate({ "  " .. expr })
    end
  end)
end

function M.evaluate_selection()
  local from, to, mode = vim.fn.getpos("v"), vim.fn.getpos("."), vim.fn.mode()
  local lines = vim.fn.getregion(from, to, { type = mode })
  if mode == "v" then
    -- Keep the first line's column: TLA+ aligns /\ and \/ lists by it.
    local first = (from[2] < to[2] or (from[2] == to[2] and from[3] <= to[3])) and from or to
    lines[1] = (" "):rep(first[3] - 1) .. lines[1]
  end
  vim.api.nvim_feedkeys(vim.keycode("<esc>"), "nx", false)
  evaluate(lines)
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
  local lines = vim.fn.readfile(cfg)
  local built = model.build(spec, cfg, lines)
  local opts = {
    parse_sany = M.parse_sany,
    dir = states,
    cfg = cfg,
    lines = lines,
    cwd = vim.fs.dirname(spec),
    no_deadlock = not deadlock_on(lines),
  }
  local target, config = spec, cfg
  if built.generated then
    -- TLC only searches TLA-Library when the main module is in its working directory.
    opts.model, opts.cwd = built, states
    target, config = model.MODULE .. ".tla", built:write(states)
  end
  local cmd = java(
    "-DTLA-Library=" .. vim.fs.dirname(spec),
    "tlc2.TLC",
    "-tool",
    "-workers",
    "auto",
    "-coverage",
    "1",
    "-metadir",
    states,
    "-config",
    config,
    target
  )
  require("config.tlc").run(spec, cmd, opts)
end

return M
