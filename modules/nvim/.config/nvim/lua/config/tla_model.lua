-- The TLC model (.cfg), plus what the Toolbox adds to it: TLA+ expressions where TLC only takes names.
-- Lines such as `INVARIANT big /= 4`, `CONSTANT N = 1..3` or `SYMMETRY Permutations(RM)` move to a generated module that extends the spec.
local M = {}

M.MODULE = "TLCModel"

local PREFIX = "nvim_model_"
local SECTIONS = {
  CONSTANT = "CONSTANT",
  CONSTANTS = "CONSTANT",
  INVARIANT = "INVARIANT",
  INVARIANTS = "INVARIANT",
  PROPERTY = "PROPERTY",
  PROPERTIES = "PROPERTY",
  CONSTRAINT = "CONSTRAINT",
  CONSTRAINTS = "CONSTRAINT",
  ACTION_CONSTRAINT = "ACTION_CONSTRAINT",
  ACTION_CONSTRAINTS = "ACTION_CONSTRAINT",
}
for _, name in ipairs({
  "INIT",
  "NEXT",
  "SPECIFICATION",
  "SYMMETRY",
  "VIEW",
  "CHECK_DEADLOCK",
  "POSTCONDITION",
  "ALIAS",
}) do
  SECTIONS[name] = name
end
local FORMULAS = { INVARIANT = true, PROPERTY = true, CONSTRAINT = true, ACTION_CONSTRAINT = true, SYMMETRY = true }
-- Words that make a line without any operator symbol an expression.
local RESERVED = { TRUE = true, FALSE = true, ENABLED = true, UNCHANGED = true, IF = true, LET = true, CASE = true }

---@class tla.Entry
---@field line integer
---@field section? string
---@field keyword? string the section keyword, when it is on this line
---@field indent string
---@field body string without the keyword and comments
---@field disabled? boolean a commented-out invariant or property

---@return tla.Entry[] one per line
function M.parse(lines)
  local entries, section, in_comment = {}, nil, false
  for i, line in ipairs(lines) do
    local entry = { line = i, indent = line:match("^%s*"), body = "" }
    local off, off_body = line:match("^%s*\\%*%s*(%u+)%s+(.-)%s*$")
    if in_comment then
      in_comment = not line:find("*)", 1, true)
    elseif line:match("^%s*%(%*") then
      in_comment = not line:find("*)", 1, true)
    elseif off and (SECTIONS[off] == "INVARIANT" or SECTIONS[off] == "PROPERTY") then
      entry.section, entry.body, entry.disabled = SECTIONS[off], off_body, true
    else
      local body = vim.trim((line:gsub("\\%*.*$", "")))
      local word, rest = body:match("^([%u_]+)%f[^%w_]%s*(.*)$")
      if word and SECTIONS[word] then
        section, entry.keyword, body = SECTIONS[word], word, rest
      end
      entry.section, entry.body = section, body
    end
    entries[i] = entry
  end
  return entries
end

local function only_names(text)
  for word in text:gmatch("%S+") do
    if not word:match("^[%w_!]+$") or RESERVED[word] then
      return false
    end
  end
  return true
end

-- Whether TLC's own .cfg grammar takes this constant value: numbers, strings, model values and sets of them.
local function plain_value(operator, value)
  if operator == "<-" then
    return value:match("^[%w_!]+$") or value:match("^%[[%w_]+%]%s*[%w_!]+$")
  end
  local rest = (" " .. value):gsub('"[^"]*"', ""):gsub("([%s{,])%-(%d)", "%1%2")
  -- A second assignment on the line is valid too.
  return rest:match("^[%w_%s{},]*$") or rest:find("[%w_}]%s+[%a_][%w_]*%s*=") or rest:find("<-", 1, true)
end

-- Names the model takes from the spec, and expressions that contain some. Columns are 0-based.
---@return {line: integer, col: integer, name?: string, expr?: string}[]
function M.mentions(lines)
  local found = {}
  for i, entry in ipairs(M.parse(lines)) do
    local head = entry.disabled and #lines[i]:match("^%s*\\%*%s*%u+")
      or #entry.indent + (entry.keyword and #entry.keyword or 0)
    local start = entry.body ~= "" and lines[i]:find(entry.body, head + 1, true)
    if start and entry.section and entry.section ~= "CHECK_DEADLOCK" then
      local function add(col, name, expr)
        table.insert(found, { line = i, col = start + col - 2, name = name, expr = expr })
      end
      local constant = entry.section == "CONSTANT"
      local operator, at, value = entry.body:match("^[%w_]+%s*([=<]%-?)%s*()(.+)$")
      if constant and operator and not plain_value(operator, value) then
        add(1, entry.body:match("^[%w_]+"))
        add(at, nil, value)
      elseif constant then
        for col, name in entry.body:gmatch("()([%w_]+)%s*=") do
          add(col, name)
        end
        for col, name, to, definition in entry.body:gmatch("()([%w_]+)%s*<%-%s*()([%w_]*)") do
          add(col, name)
          if definition ~= "" then
            add(to, definition)
          end
        end
      elseif FORMULAS[entry.section] and not only_names(entry.body) then
        add(1, nil, entry.body)
      else
        for col, name in entry.body:gmatch("()([%w_]+)") do
          add(col, name)
        end
      end
    end
  end
  return found
end

---@class tla.Model
---@field cfg string[] lines for TLC
---@field module string[] the generated module
---@field generated boolean whether TLC needs the module
---@field path string the user's .cfg
---@field lines string[] its lines
local Model = {}
Model.__index = Model

-- Build what TLC runs. With `eval`, only the constants stay and TLC prints that expression instead of checking.
---@param eval? string[]
function M.build(spec, path, lines, eval)
  local name = vim.fn.fnamemodify(spec, ":t:r")
  local self = setmetatable({ path = path, lines = lines, cfg = {}, exprs = {}, generated = eval ~= nil }, Model)
  self.module = { ("---- MODULE %s ----"):format(M.MODULE), ("EXTENDS %s, TLC"):format(name) }

  local function define(expr, line)
    local id = PREFIX .. (#self.exprs + 1)
    -- On its own line, so an error in column 1 belongs to the expression before it.
    vim.list_extend(self.module, { id .. " ==", "  " .. expr })
    table.insert(self.exprs, { id = id, text = expr, line = line, at = #self.module })
    self.generated = true
    return id
  end

  for i, entry in ipairs(M.parse(lines)) do
    local out = lines[i]
    local head = entry.indent .. (entry.keyword and entry.keyword .. " " or "")
    if entry.disabled or entry.body == "" then
      out = lines[i]
    elseif FORMULAS[entry.section] and not only_names(entry.body) then
      out = head .. define(entry.body, i)
    elseif entry.section == "CONSTANT" then
      local constant, operator, value = entry.body:match("^([%w_]+)%s*([=<]%-?)%s*(.+)$")
      if constant and not plain_value(operator, value) then
        out = ("%s%s <- %s"):format(head, constant, define(value, i))
      end
    end
    if eval and entry.section ~= "CONSTANT" then
      out = ""
    end
    self.cfg[i] = out
  end

  if eval then
    vim.list_extend(self.module, { "nvim_eval ==" })
    vim.list_extend(self.module, eval)
    vim.list_extend(self.module, {
      'ASSUME PrintT("nvim-eval") /\\ PrintT(nvim_eval)',
      -- TLC wants a behavior that depends on a variable; this one has no states.
      "VARIABLE nvim_var",
      "nvim_init == FALSE /\\ nvim_var = 0",
      "nvim_next == FALSE /\\ nvim_var' = nvim_var",
    })
    vim.list_extend(self.cfg, { "INIT nvim_init", "NEXT nvim_next" })
  end
  table.insert(self.module, "====")
  return self
end

-- Put the user's expressions back in TLC's messages.
function Model:restore(text)
  local cfg = vim.fs.basename(self.path)
  text = text:gsub("Line (%d+), column (%d+) to line %d+, column %d+ in " .. M.MODULE, function(line, col)
    local loc = self:locate(tonumber(line), tonumber(col))
    return loc and ("%s line %d"):format(cfg, loc.l1)
  end)
  return (
    text:gsub(PREFIX .. "(%d+)", function(n)
      local expr = self.exprs[tonumber(n)]
      return expr and expr.text
    end)
  )
end

-- The .cfg line behind a position in the generated module.
function Model:locate(line, col)
  local found
  for _, expr in ipairs(self.exprs) do
    if expr.at < line or (expr.at == line and col > 1) then
      found = expr
    end
  end
  if found then
    return { path = self.path, l1 = found.line, c1 = 1, l2 = found.line, c2 = #self.lines[found.line] }
  end
end

-- Write what TLC needs to `dir`.
---@return string cfg
function Model:write(dir)
  local cfg = vim.fs.joinpath(dir, M.MODULE .. ".cfg")
  vim.fn.writefile(self.cfg, cfg)
  vim.fn.writefile(self.module, vim.fs.joinpath(dir, M.MODULE .. ".tla"))
  return cfg
end

-- Invariants and properties, on or off, as the Toolbox's checkboxes.
function M.formulas(lines)
  return vim.tbl_filter(function(entry)
    return (entry.section == "INVARIANT" or entry.section == "PROPERTY") and entry.body ~= ""
  end, M.parse(lines))
end

function M.toggle(lines, entry)
  local text = entry.section .. " " .. entry.body
  if not entry.disabled then
    text = "\\* " .. text
    -- Lines below that relied on this one's keyword need their own.
    if entry.keyword then
      for i, other in ipairs(M.parse(lines)) do
        if i > entry.line and other.body ~= "" and not other.disabled then
          if not other.keyword then
            lines[i] = entry.keyword .. " " .. vim.trim(lines[i])
          end
          break
        end
      end
    end
  else
    -- Turning it on starts a section, so the lines below must not join it.
    local section
    for i, other in ipairs(M.parse(lines)) do
      if i < entry.line and not other.disabled then
        section = other.section or section
      elseif i > entry.line and other.body ~= "" and not other.disabled then
        if not other.keyword and section then
          lines[i] = section .. " " .. vim.trim(lines[i])
        end
        break
      end
    end
  end
  lines[entry.line] = text
end

return M
