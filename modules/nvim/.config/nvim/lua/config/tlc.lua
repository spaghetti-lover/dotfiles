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
---@field messages tlc.Message[] the same output, taken apart
---@field view? "table"|"list" how the panel shows the error trace
---@field collapsed table<integer, boolean> error trace states shown without their variables
---@field errors {code?: integer, text: string, loc?: table}[]
---@field states table[]
---@field output string[] what the spec prints

---@class tlc.Message
---@field code? integer nil for what is printed outside a message
---@field class? integer 1 is an error, 3 a warning
---@field lines string[]
local run ---@type tlc.Run?
local buf ---@type integer?
local win ---@type snacks.win?
local locations = {} ---@type table<integer, table> panel line to spec range
local state_lines = {} ---@type table<integer, integer> panel line to error trace state
local trace_view ---@type "table"|"list"|nil the chosen view of the error trace; nil for a table where it fits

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
  -- The message of a Java exception can start in the middle of a line.
  local before, marker = line:match("^(.-)%s*(@!@!@STARTMSG .*)$")
  if before and before:find("[^%s:]") and r.message then
    table.insert(r.message.lines, before)
  end
  line = marker or line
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
      table.insert(r.messages, { code = message.code, class = message.class, lines = message.lines })
      on_message(r, message.code, message.class, message.lines)
    end
  elseif r.message then
    table.insert(r.message.lines, line)
  elseif line ~= "" then
    table.insert(r.messages, { lines = { line } })
    if r.started then
      table.insert(r.output, line)
    end
  end
end

-- Lines made of highlighted pieces.
---@class tlc.Page
---@field lines string[]
---@field marks {row: integer, from: integer, to: integer, hl: string}[]
---@field locs table<integer, table>
local Page = {}
Page.__index = Page

local function new_page()
  return setmetatable({ lines = {}, marks = {}, locs = {} }, Page)
end

---@param pieces {[1]: string, [2]?: string}[] text and highlight
function Page:row(pieces, loc)
  local text = ""
  for _, piece in ipairs(pieces) do
    if piece[2] then
      local mark = { row = #self.lines, from = #text, to = #text + #piece[1], hl = piece[2] }
      table.insert(self.marks, mark)
    end
    text = text .. piece[1]
  end
  table.insert(self.lines, text)
  self.locs[#self.lines] = loc
end

function Page:add(text, hl, loc)
  for _, line in ipairs(vim.split(text, "\n")) do
    self:row({ { line, hl } }, loc)
  end
end

function Page:title(text, hint)
  if #self.lines > 0 then
    self:row({ { "" } })
  end
  self:row({ { text, "Title" }, { hint and "  " .. hint or "", "Comment" } })
end

function Page:show(target)
  vim.bo[target].modifiable = true
  vim.api.nvim_buf_set_lines(target, 0, -1, false, self.lines)
  vim.bo[target].modifiable = false
  vim.api.nvim_buf_clear_namespace(target, ns, 0, -1)
  for _, mark in ipairs(self.marks) do
    vim.api.nvim_buf_set_extmark(target, ns, mark.row, mark.from, {
      end_col = mark.to,
      hl_group = mark.hl,
    })
  end
end

function Page:append(other)
  local offset = #self.lines
  vim.list_extend(self.lines, other.lines)
  for _, mark in ipairs(other.marks) do
    table.insert(self.marks, vim.tbl_extend("force", mark, { row = mark.row + offset }))
  end
  for line, loc in pairs(other.locs) do
    self.locs[line + offset] = loc
  end
end

local function pad(text, width)
  return text .. (" "):rep(width - vim.fn.strdisplaywidth(text))
end

local function shorten(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  return vim.fn.strcharpart(text, 0, width - 1) .. "…"
end

local function widest(texts)
  local width = 0
  for _, text in ipairs(texts) do
    width = math.max(width, vim.fn.strdisplaywidth(text))
  end
  return width
end

local function state_values(state)
  local values = {}
  for _, var in ipairs(state and state.vars or {}) do
    values[var.name] = table.concat(var.value, "\n")
  end
  return values
end

-- One state after another, each with its variables, like the Toolbox.
---@param at table<integer, integer> filled with the state of each line
local function trace_list(r, page, at)
  local names = {}
  for _, state in ipairs(r.states) do
    for _, var in ipairs(state.vars) do
      table.insert(names, var.name)
    end
  end
  local width = widest(names)
  for i, state in ipairs(r.states) do
    local first = #page.lines + 1
    local collapsed = r.collapsed[i]
    local arrow = #state.vars == 0 and "  " or collapsed and "▸ " or "▾ "
    page:row({
      { arrow, "Comment" },
      { ("%-3s "):format(state.number or ""), "Number" },
      { state.title, "Function" },
      { state.loc and ("  line %d"):format(state.loc.l1) or "", "Comment" },
    }, state.loc)
    local before = state_values(r.states[i - 1])
    for _, var in ipairs(collapsed and {} or state.vars) do
      local value = table.concat(var.value, "\n")
      local old = before[var.name]
      local changed = old ~= nil and old ~= value
      for j, line in ipairs(var.value) do
        local pieces = {
          { "      " },
          { pad(j == 1 and var.name or "", width), "Identifier" },
          { "  " },
          { line, changed and "DiffText" or nil },
        }
        if changed and j == 1 and #var.value == 1 and not old:find("\n") then
          table.insert(pieces, { "  was " .. shorten(old, 40), "Comment" })
        end
        page:row(pieces, state.loc)
      end
    end
    for line = first, #page.lines do
      at[line] = i
    end
  end
end

local CELL = 30 -- a table column gets at least this much of its values; the list shows them whole

-- The widest a column may be for all of them to fit in `space`: only the long ones are cut.
---@param widths integer[]
local function column_limit(widths, space)
  widths = vim.deepcopy(widths)
  table.sort(widths)
  for i, width in ipairs(widths) do
    local share = math.floor(space / (#widths - i + 1))
    if width > share then
      return math.max(share, CELL)
    end
    space = space - width
  end
  return math.huge
end

-- One line for each state and a column for each variable, cut to fit in `width` where possible.
---@param at table<integer, integer> filled with the state of each line
local function trace_table(r, page, width, at)
  local names, titles, columns = {}, { "Action" }, {}
  local function cell(value)
    return (value:gsub("%s*\n%s*", " "))
  end
  for _, state in ipairs(r.states) do
    table.insert(titles, state.title)
    for name, value in pairs(state_values(state)) do
      columns[name] = columns[name] or { name }
      table.insert(columns[name], cell(value))
    end
    for _, var in ipairs(state.vars) do
      if not vim.list_contains(names, var.name) then
        table.insert(names, var.name)
      end
    end
  end
  local title_width = widest(titles)
  local head = { { ("   #  %s  Line "):format(pad("Action", title_width)), "Comment" } }
  local rule = ("─"):rep(title_width + 13)
  local widths = {}
  for _, name in ipairs(names) do
    columns[name] = widest(columns[name])
    table.insert(widths, columns[name])
  end
  -- Each column also takes a border and a space on both sides.
  local limit = column_limit(widths, width - (title_width + 13) - 3 * #names)
  for _, name in ipairs(names) do
    columns[name] = math.max(math.min(columns[name], limit), vim.fn.strdisplaywidth(name))
    vim.list_extend(head, { { "│", "Comment" }, { " " .. pad(name, columns[name]) .. " ", "Identifier" } })
    rule = rule .. "┼" .. ("─"):rep(columns[name] + 2)
  end
  page:row(head)
  page:row({ { rule, "Comment" } })
  for i, state in ipairs(r.states) do
    local before, values = state_values(r.states[i - 1]), state_values(state)
    local pieces = {
      { ("%4s  "):format(state.number or ""), "Number" },
      { pad(state.title, title_width), "Function" },
      { ("  %4s "):format(state.loc and state.loc.l1 or ""), "Comment" },
    }
    for _, name in ipairs(names) do
      local value = values[name]
      local changed = value and before[name] and before[name] ~= value
      table.insert(pieces, { "│", "Comment" })
      local text = pad(shorten(cell(value or ""), columns[name]), columns[name])
      table.insert(pieces, { " " .. text .. " ", changed and "DiffText" or nil })
    end
    page:row(pieces, state.loc)
    at[#page.lines] = i
  end
end

-- The error trace in the chosen view, or as a table unless that is wider than the window.
---@return "table"|"list"
local function add_trace(r, page, width, at)
  local grid, grid_at = new_page(), {}
  trace_table(r, grid, width, grid_at)
  local view = trace_view or (widest(grid.lines) <= width and "table" or "list")
  page:title("Error trace", view == "table" and "t list" or "t table · <Tab> fold")
  if view == "table" then
    for line, state in pairs(grid_at) do
      at[line + #page.lines] = state
    end
    page:append(grid)
  else
    trace_list(r, page, at)
  end
  return view
end

-- Whether the model on disk is no longer the one this run checked.
local function model_changed(r)
  return not r.running and (not vim.uv.fs_stat(r.cfg) or not vim.deep_equal(vim.fn.readfile(r.cfg), r.cfg_lines))
end

local function render(r)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local page = new_page()
  locations, state_lines = page.locs, {}
  local function add(...)
    page:add(...)
  end

  if model_changed(r) then
    add("! The model changed after this run: \\c checks again", "DiagnosticWarn")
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
      add("  Fine if the spec is meant to stop here: \\i can turn this check off", "Comment")
    end
  end

  local stats = {}
  for _, stat in ipairs({
    { r.generated, "%s states" },
    { r.distinct, "%s distinct" },
    { r.depth, "depth %s" },
    { r.time, "%s" },
    { r.no_deadlock and "off", "deadlock check %s (\\i)" },
  }) do
    if stat[1] then
      table.insert(stats, stat[2]:format(stat[1]))
    end
  end
  if #stats > 0 then
    add("  " .. table.concat(stats, " · "), "Comment")
  end

  if #r.states > 0 then
    local panel = vim.fn.bufwinid(buf)
    local width = vim.o.columns
    if panel ~= -1 then
      width = vim.api.nvim_win_get_width(panel) - vim.fn.getwininfo(panel)[1].textoff
    end
    r.view = add_trace(r, page, width, state_lines)
  end

  if #r.actions > 0 then
    page:title("Actions")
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
    page:title("Output")
    add(table.concat(r.output, "\n"))
  end

  page:show(buf)
end

local function clear_action()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    vim.api.nvim_buf_clear_namespace(b, action_ns, 0, -1)
  end
end

-- Show a place in the spec; `enter` also goes there.
local function show_location(loc, enter)
  clear_action()
  if not run or not loc then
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

-- The action behind the panel's current line.
local function show_action(enter)
  show_location(locations[vim.api.nvim_win_get_cursor(0)[1]], enter)
end

local function panel_cursor(line)
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  show_action(false)
end

local function state_start(state)
  for line = 1, vim.api.nvim_buf_line_count(0) do
    if state_lines[line] == state then
      return line
    end
  end
end

local function next_state(step)
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local state = state_lines[line]
  local target
  if state then
    target = state_start(state + step)
  elseif step > 0 then
    target = state_start(1)
  end
  if target then
    panel_cursor(target)
  end
end

local function toggle_state()
  local state = state_lines[vim.api.nvim_win_get_cursor(0)[1]]
  if run and state and run.view == "list" then
    run.collapsed[state] = not run.collapsed[state]
    render(run)
    panel_cursor(state_start(state))
  end
end

-- Fold every state, or unfold them all if they are.
local function toggle_all_states()
  if not run or #run.states == 0 or run.view ~= "list" then
    return
  end
  local state = state_lines[vim.api.nvim_win_get_cursor(0)[1]] or 1
  local fold = false
  for i in ipairs(run.states) do
    fold = fold or not run.collapsed[i]
  end
  for i in ipairs(run.states) do
    run.collapsed[i] = fold
  end
  render(run)
  panel_cursor(state_start(state))
end

local function toggle_trace_view()
  trace_view = run.view == "table" and "list" or "table"
  render(run)
end

local function switch_trace_view()
  if run and #run.states > 0 then
    local state = state_lines[vim.api.nvim_win_get_cursor(0)[1]] or 1
    toggle_trace_view()
    panel_cursor(state_start(state))
  end
end

-- TLC's message codes, by the part of the log they belong to.
local LOG_SECTIONS = {}
for section, codes in pairs({
  Setup = { 2262, 2401, 2187 },
  Parsing = { 2220, 2219 },
  Search = { 2185, 2189, 2190 },
  Result = { SUCCESS },
  Coverage = { COVERAGE, INIT_COVERAGE, ACTION_COVERAGE, 2774, 2221, 2202 },
  Statistics = { PROGRESS, STATS, DEPTH, 2268, FINISHED },
  ["Error trace"] = { STATE, STUTTERING, BACK_TO_STATE, 2121, 2264 },
}) do
  for _, code in ipairs(codes) do
    LOG_SECTIONS[code] = section
  end
end
-- Only said to mark the start or the end of something the sections already show.
local LOG_SKIPPED = { [2220] = true, [2219] = true, [COVERAGE] = true, [2202] = true, [2121] = true, [2264] = true }

-- What to read first.
local LOG_ORDER = { "Result", "Error trace", "Output", "Coverage", "Statistics", "Search", "Parsing", "Setup" }

-- What TLC said, without its markers and grouped under titles.
local function log_page(r, width)
  local sections, page = {}, nil ---@type table<string, tlc.Page>, tlc.Page
  local parsed = {}
  local function enter(name)
    if name or not page then
      name = name or "Setup"
      sections[name] = sections[name] or new_page()
      page = sections[name]
    end
  end
  local function flush_parsed()
    if #parsed > 0 then
      enter("Parsing")
      page:add("  Read " .. table.concat(parsed, ", "))
      parsed = {}
    end
  end
  local started = false
  for _, message in ipairs(r.messages) do
    local text = table.concat(message.lines, "\n"):gsub("%s+$", "")
    text = r.model and r.model:restore(text) or text
    local module = not message.code and text:match("^Parsing file .-([^/]+)%.tla")
    started = started or message.code == STARTING
    if module then
      table.insert(parsed, module)
    elseif not message.code and text:match("^Semantic processing of module") then
      -- Repeats the list of parsed modules.
    else
      flush_parsed()
      local is_error = message.class == 1 and not TRACE_HEADERS[message.code]
      enter(
        is_error and "Result"
          or LOG_SECTIONS[message.code]
          or (not message.code and (started and "Output" or "Parsing"))
          or nil
      )
      local loc = location(message.lines[1] or "")
      if text == "" or LOG_SKIPPED[message.code] or LOG_SECTIONS[message.code] == "Error trace" then
        -- Nothing to show.
      elseif loc and LOG_SECTIONS[message.code] == "Coverage" then
        local name, distinct, generated = text:match("^<(.-) line .*>: ([%d,]+):([%d,]+)")
        name = name or text:match("^<(.-) line ")
        if name then
          page:row({
            { "  " .. name, "Function" },
            { ("  line %d"):format(loc.l1), "Comment" },
            { generated and ("  %s states · %s new"):format(generated, distinct) or "" },
          }, loc)
        else
          local indent, count = text:match("^([%s|]*)line .*: ([%d,]+)")
          local lines = loc.l1 == loc.l2 and ("line %d"):format(loc.l1) or ("lines %d-%d"):format(loc.l1, loc.l2)
          page:row({
            { "  " .. (indent or "  "):gsub("|", "  ") .. lines, "Comment" },
            { count and "  ran " .. count .. "×" or "" },
          }, loc)
        end
      else
        local parse_error = r.parse_failed and not message.code and not started
        local hl = (is_error or parse_error) and "DiagnosticError"
          or message.class == 3 and "DiagnosticWarn"
          or message.code == SUCCESS and "DiagnosticOk"
          or nil
        page:add("  " .. text:gsub("\n%s*", "\n    "), hl, error_location(r, text))
      end
    end
  end
  flush_parsed()

  local out = new_page()
  local order = vim.deepcopy(LOG_ORDER)
  if r.parse_failed then
    table.insert(order, 1, "Parsing") -- the errors are there
  end
  for _, name in ipairs(order) do
    if name == "Error trace" and #r.states > 0 then
      add_trace(r, out, width, {})
    elseif sections[name] and #sections[name].lines > 0 then
      out:title(name)
      out:append(sections[name])
      sections[name] = nil
    end
  end
  return out
end

local function show_log()
  if not run then
    return
  end
  local r, raw = run, false
  local width = math.floor(vim.o.columns * 0.8)
  local page = log_page(r, width)
  local function fill(log)
    local shown = page
    if raw then
      shown = new_page()
      shown:add(table.concat(r.raw, "\n"))
    end
    shown:show(log.buf)
    log:set_title(raw and " TLC log (raw) " or " TLC log ")
  end
  local function jump(step)
    local at = vim.api.nvim_win_get_cursor(0)[1] + step
    while not raw and page.lines[at] do
      -- Titles are the only lines without an indent.
      if page.lines[at]:match("^%a") then
        return vim.api.nvim_win_set_cursor(0, { at, 0 })
      end
      at = at + step
    end
  end
  local log = Snacks.win({
    position = "float",
    border = "rounded",
    title = " TLC log ",
    footer = " <cr> go to spec · ]] next section · R raw · q close ",
    footer_pos = "right",
    width = 0.8,
    height = 0.8,
    wo = { wrap = true, linebreak = true, breakindent = true, cursorline = true },
    keys = {
      q = "close",
      R = function(self)
        raw = not raw
        fill(self)
      end,
      t = function(self)
        if not raw and #r.states > 0 then
          toggle_trace_view()
          page = log_page(r, width)
          fill(self)
        end
      end,
      ["]]"] = function()
        jump(1)
      end,
      ["[["] = function()
        jump(-1)
      end,
      ["<cr>"] = function(self)
        local loc = not raw and page.locs[vim.api.nvim_win_get_cursor(0)[1]]
        if loc then
          self:close()
          show_location(loc, true)
        end
      end,
    },
  })
  fill(log)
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
    ["<tab>"] = { toggle_state, "Fold State" },
    za = { toggle_state, "Fold State" },
    ["<s-tab>"] = { toggle_all_states, "Fold All States" },
    ["]]"] = {
      function()
        next_state(1)
      end,
      "Next State",
    },
    ["[["] = {
      function()
        next_state(-1)
      end,
      "Previous State",
    },
    t = { switch_trace_view, "Trace as Table or List" },
    L = { show_log, "Full Log" },
    q = { M.toggle, "Hide" },
    ["<localleader>c"] = { tla.check, "TLA+ Model Check (TLC)" },
    ["<localleader>i"] = { tla.invariants, "TLA+ What to Check" },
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
  render(run) -- the trace table depends on the width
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

-- Show whether the result still matches the model.
function M.refresh()
  if run and not run.running then
    render(run)
  end
end

function M.stop()
  if run and run.running then
    run.stopped = true
    run.job:kill("sigterm")
  end
end

---@param opts {parse_sany: function, dir: string, cwd: string, no_deadlock: boolean, cfg: string, lines: string[], model?: tla.Model}
function M.run(spec, cmd, opts)
  if run and run.running then
    run.job:kill("sigterm")
  end
  local r = {
    spec = spec,
    no_deadlock = opts.no_deadlock,
    cfg = opts.cfg,
    cfg_lines = opts.lines,
    model = opts.model,
    running = true,
    raw = {},
    messages = {},
    collapsed = {},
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

vim.api.nvim_create_autocmd("BufWritePost", { pattern = "*.cfg", callback = M.refresh })

vim.api.nvim_create_autocmd("WinResized", {
  callback = function()
    if run and win and win:valid() and vim.list_contains(vim.v.event.windows, win.win) then
      vim.api.nvim_win_call(win.win, function()
        local view = vim.fn.winsaveview()
        render(run)
        vim.fn.winrestview(view)
      end)
    end
  end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    if run and run.running then
      run.job:kill("sigterm")
    end
  end,
})

return M
