-- Runs TLC and shows its result like the TLA+ Toolbox: status, statistics and a browsable error trace.
local M = {}

local ns = vim.api.nvim_create_namespace("tlc")
local action_ns = vim.api.nvim_create_namespace("tlc_action")

-- TLC message codes, from tlc2/output/EC.java.
local STARTING, SUCCESS, PARSE_FAILED = 2185, 2193, 3002
local GENERAL = 2171 -- without text when SANY crashes
local PROGRESS, STATS, DEPTH, FINISHED = 2200, 2199, 2194, 2186
local COVERAGE, INIT_COVERAGE, ACTION_COVERAGE = 2201, 2773, 2772
local DEADLOCK, TRACE_HEADERS = 2114, { [2121] = true, [2264] = true }
local STATE, STUTTERING, BACK_TO_STATE = 2217, 2218, 2122

---@class tlc.Run
---@field spec string
---@field job? vim.SystemObj
---@field running boolean
---@field no_deadlock boolean the model turns the deadlock check off
---@field model? tla.Model set when TLC runs a generated module
---@field actions {name: string, distinct: string, generated: string, loc: table}[] coverage
---@field raw string[] every output line
---@field errors {code?: integer, text: string, loc?: table}[]
---@field states table[]
---@field output string[] what the spec prints
local run ---@type tlc.Run?
local buf ---@type integer?
local win ---@type snacks.win?
local locations = {} ---@type table<integer, table> panel line to spec range

local function location(text)
  local l1, c1, l2, c2, module = text:match("line (%d+), col (%d+) to line (%d+), col (%d+) of module ([%w_]+)")
  if l1 then
    return { l1 = tonumber(l1), c1 = tonumber(c1), l2 = tonumber(l2), c2 = tonumber(c2), module = module }
  end
end

-- Like location, but errors in the generated module point at the .cfg.
local function error_location(r, text)
  local loc = location(text)
  if not loc then
    -- A list of nested expressions, where the last one is the culprit.
    for l1, c1, l2, c2, module in text:gmatch("%d+%. Line (%d+), column (%d+) to line (%d+), column (%d+) in ([%w_]+)") do
      loc = { l1 = tonumber(l1), c1 = tonumber(c1), l2 = tonumber(l2), c2 = tonumber(c2), module = module }
    end
  end
  if loc and r.model and loc.module == require("config.tla_model").MODULE then
    return r.model:locate(loc.l1, loc.c1)
  end
  return loc
end

local function parse_state(code, lines)
  local number, title = lines[1]:match("^(%d+): (.*)")
  local state = { number = number, title = title or lines[1], vars = {}, loc = location(lines[1]) }
  if code == STATE and title then
    state.title = title:match("^<(.-) line %d+, col") or title:match("^<(.*)>$") or title
  end
  for i = 2, #lines do
    local name, value = lines[i]:match("^/\\ ([%w_]+) = (.*)")
    if not name and i == 2 then
      name, value = lines[i]:match("^([%w_]+) = (.*)") -- a spec with a single variable
    end
    if name then
      table.insert(state.vars, { name = name, value = { value } })
    elseif lines[i] ~= "" and #state.vars > 0 then
      table.insert(state.vars[#state.vars].value, lines[i])
    end
  end
  return state
end

local function on_message(r, code, class, lines)
  local text = vim.trim(table.concat(lines, "\n"))
  if code == STATE or code == STUTTERING or code == BACK_TO_STATE then
    table.insert(r.states, parse_state(code, lines))
  elseif code == STARTING then
    r.started = true
  elseif code == SUCCESS then
    r.success = true
  elseif code == PARSE_FAILED or (code == GENERAL and text == "") then
    r.parse_failed = true
  elseif code == PROGRESS or code == STATS then
    r.generated = text:match("([%d,]+) states generated") or r.generated
    r.distinct = text:match("([%d,]+) distinct states") or r.distinct
    r.depth = text:match("^Progress%((%d+)%)") or r.depth
  elseif code == COVERAGE then
    r.actions = {} -- TLC repeats the whole report every minute
  elseif code == INIT_COVERAGE or code == ACTION_COVERAGE then
    local name, distinct, generated = text:match("^<(.-) line %d+, col.*>: ([%d,]+):([%d,]+)")
    if name then
      table.insert(r.actions, { name = name, distinct = distinct, generated = generated, loc = location(text) })
    end
  elseif code == DEPTH then
    r.depth = text:match("(%d+)%.$") or r.depth
  elseif code == FINISHED then
    r.time = text:match("^Finished in (.-) at")
  elseif class == 1 and not TRACE_HEADERS[code] and text ~= "" then
    local loc = error_location(r, text)
    table.insert(r.errors, { code = code, text = r.model and r.model:restore(text) or text, loc = loc })
  end
end

local function on_line(r, line)
  table.insert(r.raw, line)
  local code, class = line:match("^@!@!@STARTMSG (%d+):(%d+)")
  if code then
    r.message = { code = tonumber(code), class = tonumber(class), lines = {}, parent = r.message }
  elseif line:match("^@!@!@ENDMSG") and r.message then
    local message = r.message
    r.message = message.parent
    if message.parent then
      -- The cause of an evaluation error comes nested in the error itself.
      vim.list_extend(message.parent.lines, message.lines)
    else
      on_message(r, message.code, message.class, message.lines)
    end
  elseif r.message then
    table.insert(r.message.lines, line)
  elseif r.started and line ~= "" then
    table.insert(r.output, line)
  end
end

local function render(r)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local lines, marks = {}, {}
  locations = {}
  local function add(text, hl, loc)
    for _, line in ipairs(vim.split(text, "\n")) do
      table.insert(lines, line)
      if hl then
        table.insert(marks, { #lines - 1, 0, #line, hl })
      end
      locations[#lines] = loc
    end
  end

  if r.running then
    add("● Running…", "DiagnosticInfo")
  elseif r.stopped then
    add("■ Stopped", "DiagnosticWarn")
  elseif r.success then
    add("✓ No error found", "DiagnosticOk")
  elseif #r.errors == 0 then
    add("✗ TLC failed", "DiagnosticError")
  end
  for i, err in ipairs(r.errors) do
    add((i == 1 and "✗ " or "  ") .. err.text:gsub("\n", "\n  "), "DiagnosticError", err.loc)
    if err.code == DEADLOCK then
      add("  Fine if the spec is meant to stop here: \\d turns this check off", "Comment")
    end
  end

  local stats = {}
  for _, stat in ipairs({
    { r.generated, "%s states" },
    { r.distinct, "%s distinct" },
    { r.depth, "depth %s" },
    { r.time, "%s" },
    { r.no_deadlock and "off", "deadlock check %s (\\d)" },
  }) do
    if stat[1] then
      table.insert(stats, stat[2]:format(stat[1]))
    end
  end
  if #stats > 0 then
    add("  " .. table.concat(stats, " · "), "Comment")
  end

  if #r.states > 0 then
    add("")
    add("Error trace", "Title")
  end
  local previous
  for _, state in ipairs(r.states) do
    local where = state.loc and ("  line %d"):format(state.loc.l1) or ""
    add(("%s  %s%s"):format(state.number or "", state.title, where), "Function", state.loc)
    local values, width = {}, 0
    for _, var in ipairs(state.vars) do
      width = math.max(width, #var.name)
    end
    for _, var in ipairs(state.vars) do
      local value = table.concat(var.value, "\n")
      values[var.name] = value
      local indent = "\n" .. (" "):rep(width + 7)
      local text = ("    %s = %s"):format(var.name .. (" "):rep(width - #var.name), (value:gsub("\n", indent)))
      add(text, previous and previous[var.name] ~= value and "DiffText" or nil, state.loc)
    end
    previous = values
  end

  if #r.actions > 0 then
    add("")
    add("Actions", "Title")
    local width = 0
    for _, action in ipairs(r.actions) do
      width = math.max(width, #action.name)
    end
    for _, action in ipairs(r.actions) do
      local never = r.success and action.generated == "0"
      local text = ("    %s  %s states · %s new"):format(
        action.name .. (" "):rep(width - #action.name),
        action.generated,
        action.distinct
      )
      add(text .. (never and "  never happens" or ""), never and "DiagnosticWarn" or nil, action.loc)
    end
  end

  if #r.output > 0 then
    add("")
    add("Output", "Title")
    add(table.concat(r.output, "\n"))
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
end

local function clear_action()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    vim.api.nvim_buf_clear_namespace(b, action_ns, 0, -1)
  end
end

-- Show the action behind the panel's current line in the spec; `enter` also goes there.
local function show_action(enter)
  clear_action()
  local loc = run and locations[vim.api.nvim_win_get_cursor(0)[1]]
  if not loc then
    return
  end
  local path = loc.path or vim.fs.joinpath(vim.fs.dirname(run.spec), loc.module .. ".tla")
  local target = vim.fn.bufnr(path)
  local target_win = target ~= -1 and vim.fn.bufwinid(target) or -1
  if target_win == -1 then
    if not enter or not vim.uv.fs_stat(path) then
      return
    end
    vim.cmd("aboveleft split " .. vim.fn.fnameescape(path))
    target, target_win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  end
  if loc.l2 > vim.api.nvim_buf_line_count(target) then
    return
  end
  vim.api.nvim_win_set_cursor(target_win, { loc.l1, loc.c1 - 1 })
  if enter then
    vim.api.nvim_set_current_win(target_win)
  else
    vim.hl.range(target, action_ns, "Visual", { loc.l1 - 1, loc.c1 - 1 }, { loc.l2 - 1, loc.c2 })
  end
end

local function show_log()
  if run then
    Snacks.win({
      text = run.raw,
      position = "float",
      border = "rounded",
      title = " TLC log ",
      width = 0.8,
      height = 0.8,
      keys = { q = "close" },
    })
  end
end

local function panel_buf()
  if buf and vim.api.nvim_buf_is_valid(buf) then
    return buf
  end
  buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].filetype = "tlc"
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      show_action(false)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "BufWinLeave" }, { buffer = buf, callback = clear_action })
  local tla = require("config.tla")
  for lhs, map in pairs({
    ["<cr>"] = {
      function()
        show_action(true)
      end,
      "Go to Action",
    },
    L = { show_log, "Full Log" },
    q = { M.toggle, "Hide" },
    ["<localleader>c"] = { tla.check, "TLA+ Model Check (TLC)" },
    ["<localleader>d"] = { tla.toggle_deadlock, "TLA+ Toggle Deadlock Check" },
    ["<localleader>i"] = { tla.invariants, "TLA+ Invariants and Properties" },
    ["<localleader>e"] = { tla.evaluate, "TLA+ Evaluate Expression" },
    ["<localleader>m"] = { tla.toggle_config, "TLA+ Toggle Model (.cfg)" },
    ["<localleader>o"] = { M.toggle, "TLA+ Toggle TLC Result" },
    ["<localleader>x"] = { M.stop, "TLA+ Stop TLC" },
  }) do
    vim.keymap.set("n", lhs, map[1], { buffer = buf, desc = map[2] })
  end
  return buf
end

local function open()
  local spec_win = vim.fn.bufwinid(run.spec)
  win = Snacks.win({
    buf = panel_buf(),
    position = "bottom",
    relative = "win",
    win = spec_win ~= -1 and spec_win or nil,
    height = 0.4,
    enter = false,
    wo = {
      winbar = (" TLC %s %%=<cr> go to action · L log · q hide "):format(
        vim.fs.basename(run.spec):gsub("%%", "%%%%")
      ),
      wrap = false,
      cursorline = true,
    },
  })
end

-- The spec whose result the current buffer shows.
function M.panel_spec()
  if run and vim.api.nvim_get_current_buf() == buf then
    return run.spec
  end
end

function M.toggle()
  if win and win:valid() then
    win:close()
  elseif run then
    open()
  else
    vim.notify("No TLC result yet, run a check first", vim.log.levels.INFO, { title = "TLC" })
  end
end

function M.stop()
  if run and run.running then
    run.stopped = true
    run.job:kill("sigterm")
  end
end

---@param opts {parse_sany: function, dir: string, cwd: string, no_deadlock: boolean, model?: tla.Model}
function M.run(spec, cmd, opts)
  if run and run.running then
    run.job:kill("sigterm")
  end
  local r = {
    spec = spec,
    no_deadlock = opts.no_deadlock,
    model = opts.model,
    running = true,
    raw = {},
    errors = {},
    states = {},
    actions = {},
    output = {},
  }
  run = r
  panel_buf()
  render(r)
  if not (win and win:valid()) then
    open()
  end

  local function reader()
    local rest = ""
    return function(_, data)
      if not data then
        if rest ~= "" then
          on_line(r, rest)
          rest = ""
        end
        return
      end
      local lines = vim.split(rest .. data, "\r?\n")
      rest = table.remove(lines)
      for _, line in ipairs(lines) do
        on_line(r, line)
      end
      if not r.pending then
        r.pending = true
        vim.schedule(function()
          r.pending = false
          if run == r and r.running then
            render(r)
          end
        end)
      end
    end
  end

  r.job = vim.system(
    cmd,
    { text = true, cwd = opts.cwd, stdout = reader(), stderr = reader() },
    vim.schedule_wrap(function()
      vim.fn.delete(opts.dir, "rf")
      if run ~= r then
        return
      end
      r.running = false
      local spec_buf = vim.fn.bufnr(spec)
      local module = vim.fn.fnamemodify(spec, ":t:r")
      local diagnostics = {}
      if r.parse_failed then
        r.errors = {}
        local generated = require("config.tla_model").MODULE
        for _, item in ipairs(opts.parse_sany(table.concat(r.raw, "\n"), module)) do
          if item.severity == vim.diagnostic.severity.ERROR then
            local l1, c1 = item.lnum + 1, item.col + 1
            local loc =
              { l1 = l1, c1 = c1, l2 = (item.end_lnum or item.lnum) + 1, c2 = item.end_col or c1, module = module }
            local text = ("line %d: %s"):format(l1, item.message)
            local line, col, message = item.message:match("^in module " .. generated .. ", line (%d+), col (%d+): (.*)")
            local cfg_loc = line and r.model and r.model:locate(tonumber(line), tonumber(col))
            if cfg_loc then
              loc = cfg_loc
              text = ("%s line %d: %s"):format(vim.fs.basename(loc.path), loc.l1, r.model:restore(message))
            end
            table.insert(r.errors, { text = text, loc = loc })
          end
        end
      end
      for _, err in ipairs(r.errors) do
        local loc = err.loc
        if loc and loc.module == module then
          table.insert(diagnostics, {
            lnum = loc.l1 - 1,
            col = loc.c1 - 1,
            end_lnum = loc.l2 - 1,
            end_col = loc.c2,
            message = err.text,
            source = "TLC",
            severity = vim.diagnostic.severity.ERROR,
          })
        end
      end
      if not r.success and not r.stopped and #r.errors == 0 then
        r.output = r.raw -- TLC never got going, so show why
      end
      if spec_buf ~= -1 then
        vim.diagnostic.set(ns, spec_buf, diagnostics)
      end
      render(r)
    end)
  )
end

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    if run and run.running then
      run.job:kill("sigterm")
    end
  end,
})

return M
