-- Keeps a TLC model (.cfg) in step with its spec: finds the behavior, the constants and what could be an invariant.
-- Works on lines and asks nothing; config.tla does the asking and the writing.
local M = {}

local index = require("config.tla_index")
local model = require("config.tla_model")

-- The code alone: comments and the insides of strings become spaces, so columns stay the same.
local function code_of(lines)
  local depth, out = 0, {}
  for i, line in ipairs(lines) do
    local kept, at = {}, 1
    while at <= #line do
      local two = line:sub(at, at + 1)
      local string = depth == 0 and line:match('^"[^"]*"', at)
      if two == "(*" then
        depth, at = depth + 1, at + 2
        table.insert(kept, "  ")
      elseif two == "*)" and depth > 0 then
        depth, at = depth - 1, at + 2
        table.insert(kept, "  ")
      elseif two == "\\*" and depth == 0 then
        break
      elseif string then
        table.insert(kept, '"' .. (" "):rep(#string - 2) .. '"')
        at = at + #string
      else
        table.insert(kept, depth > 0 and " " or line:sub(at, at))
        at = at + 1
      end
    end
    out[i] = table.concat(kept)
  end
  return out
end

local STATE, ACTION, TEMPORAL = 1, 2, 3

---@class tla.Spec
---@field mod tla.Module
---@field modules tla.Module[] the spec and the user's modules it extends
---@field broken boolean some names may be missing: a module can't be found or parsed
---@field definitions {name: string, level: integer, value: boolean}[] the spec's own, without parameters
---@field constants tla.Decl[]
local Spec = {}
Spec.__index = Spec

---@return tla.Spec
function M.read(path)
  local self = setmetatable({ mod = index.parse(path), modules = {}, definitions = {}, constants = {} }, Spec)
  local seen, standard = {}, index.standard_modules()
  self.broken = false
  local function add(mod)
    seen[mod.path] = true
    table.insert(self.modules, mod)
    self.broken = self.broken or mod.error_line ~= nil
    for _, import in ipairs(mod.imports) do
      local found = index.module_path(mod.path, import.name)
      if not found then
        self.broken = true
      elseif import.extends and not seen[found] and not vim.startswith(found, standard) then
        add(index.parse(found))
      end
    end
  end
  add(self.mod)

  local code = {}
  for _, mod in ipairs(self.modules) do
    code[mod.path] = code_of(mod.lines)
    for _, decl in ipairs(mod.decls) do
      if decl.kind == "constant" and not decl.scope then
        table.insert(self.constants, decl)
      end
    end
  end
  self.code = code

  local levels = {}
  local function level(decl, mod)
    if levels[decl] then
      return levels[decl]
    end
    levels[decl] = STATE -- a recursive definition gets here again
    local from, to = decl.node, decl.node
    local text = table.concat(vim.list_slice(code[mod.path], from[1] + 1, to[3] + 1), "\n")
    local result = STATE
    -- CASE has a [] of its own.
    local always = text:find("%f[%w]CASE%f[^%w_]") and "[][" or "[]"
    if
      vim.iter({ always, "<>", "~>", "WF_", "SF_" }):any(function(mark)
        return text:find(mark, 1, true) ~= nil
      end)
    then
      result = TEMPORAL
    elseif text:find("'", 1, true) or text:find("%f[%w]UNCHANGED%f[^%w_]") then
      result = ACTION
    end
    for _, name in ipairs(mod.names) do
      if name.name ~= decl.name and index.contains(decl.node, name.at[1], name.at[2]) then
        local other, owner = index.resolve(mod, name, name.at[1], name.at[2])
        if other and other.kind == "operator" and code[owner.path] then
          result = math.max(result, level(other, owner))
        end
      end
    end
    levels[decl] = result
    return result
  end
  local function is_value(decl, depth)
    if not decl or decl.kind ~= "operator" then
      return decl ~= nil
    elseif decl.alias and depth < 10 then
      return is_value(index.lookup(self.mod, decl.alias), depth + 1)
    end
    return decl.value or false
  end
  for i, mod in ipairs(self.modules) do
    for _, decl in ipairs(mod.decls) do
      local plain = decl.kind == "operator" and not decl.scope and not decl.forward and #(decl.params or {}) == 0
      if plain and (i == 1 or not decl.private) then
        table.insert(self.definitions, { name = decl.name, level = level(decl, mod), value = is_value(decl, 0) })
      end
    end
  end
  return self
end

-- Definitions of a level with this exact name, or else those whose name ends with it.
---@return string[]
function Spec:named(name, level)
  local found = {}
  for _, definition in ipairs(self.definitions) do
    if definition.level == level and not definition.value then
      if definition.name == name then
        return { name }
      elseif definition.name:lower():find(name:lower() .. "$") then
        table.insert(found, definition.name)
      end
    end
  end
  return found
end

-- What TLC can run, by the names people use. More than one name in a role is the user's choice.
---@return {section: string, names: string[]}[] roles
---@return string[] missing
function Spec:behavior()
  local spec = self:named("Spec", TEMPORAL)
  local init, next_ = self:named("Init", STATE), self:named("Next", ACTION)
  local standard = init[1] == "Init" and next_[1] == "Next"
  if #spec > 0 and (spec[1] == "Spec" or not standard) then
    return { { section = "SPECIFICATION", names = spec } }, {}
  end
  local missing = {}
  if #init == 0 then
    table.insert(missing, "Init")
  end
  if #next_ == 0 then
    table.insert(missing, "Next")
  end
  return { { section = "INIT", names = init }, { section = "NEXT", names = next_ } }, missing
end

-- Invariants that are safe to switch on unasked.
---@return string[]
function Spec:type_invariants()
  return self:named("TypeOK", STATE)
end

-- State formulas that the model doesn't use for something else.
---@return string[]
function Spec:invariants(lines)
  local used, found = {}, {}
  for _, entry in ipairs(model.parse(lines)) do
    if entry.section and not entry.disabled and entry.section ~= "CONSTANT" then
      for word in entry.body:gmatch("[%w_]+") do
        used[word] = true
      end
    end
  end
  for _, definition in ipairs(self.definitions) do
    local name = definition.name
    if definition.level == STATE and not definition.value and not used[name] and not name:find("Init$") then
      table.insert(found, name)
    end
  end
  return found
end

---@class tla.Assignment
---@field name string
---@field operator "="|"<-"
---@field value string
---@field from integer[] line and column of the name, 1-based
---@field value_from integer[]
---@field to integer[] line and column of the value's end, inclusive

-- The model's constants. A value may go on over the next lines.
---@return tla.Assignment[]
function M.assignments(lines)
  local found, code = {}, code_of(lines)
  local last ---@type tla.Assignment?
  for i, entry in ipairs(model.parse(lines)) do
    if entry.section ~= "CONSTANT" or entry.disabled then
      if entry.section then
        last = nil
      end
    elseif entry.body ~= "" then
      local text = code[i]:gsub("%s+$", "")
      local at = #entry.indent + (entry.keyword and #entry.keyword or 0) + 1
      -- A brace still open from the line before means this one has no names yet.
      local depth = 0
      if last then
        local value = table.concat(vim.list_slice(code, last.value_from[1], i - 1), "\n")
        depth = select(2, value:gsub("[{(%[]", "")) - select(2, value:gsub("[})%]]", ""))
      end
      local starts = {}
      if depth <= 0 then
        local first = text:match("^%s*()[%w_]+%s*=", at) or text:match("^%s*()[%w_]+%s*<%-", at)
        if first then
          table.insert(starts, first)
          -- More of them on this line, unless the value is an expression with an = of its own.
          local value = text:match("^[%w_]+%s*[=<]%-?(.*)", first)
          if not value:gsub('"[^"]*"', ""):find("[^%w_%s{},=<%[%]-]") then
            for col in text:gmatch('[%w_}%]"]%s+()[%a_][%w_]*%s*[=<]') do
              if col > first then
                table.insert(starts, col)
              end
            end
          end
        end
      end
      if last and starts[1] == nil then
        last.to = { i, #text }
      end
      for j, col in ipairs(starts) do
        local stop = starts[j + 1] and #text:sub(1, starts[j + 1] - 1):gsub("%s+$", "") or #text
        local name, operator, value_at = text:match("^([%w_]+)%s*([=<]%-?)%s*()", col)
        last = { name = name, operator = operator, from = { i, col }, value_from = { i, value_at }, to = { i, stop } }
        table.insert(found, last)
      end
    end
  end
  for _, item in ipairs(found) do
    local parts = vim.list_slice(lines, item.value_from[1], item.to[1])
    parts[#parts] = parts[#parts]:sub(1, item.to[2])
    parts[1] = parts[1]:sub(item.value_from[2])
    item.value = table.concat(vim.tbl_map(vim.trim, parts), " ")
  end
  return found
end

-- Replace a part of the lines, which may span several, with text on one line.
local function splice(lines, from, to, text)
  local joined = lines[from[1]]:sub(1, from[2] - 1) .. text .. lines[to[1]]:sub(to[2] + 1)
  for _ = from[1] + 1, to[1] do
    table.remove(lines, from[1] + 1)
  end
  lines[from[1]] = joined
end

local function find(lines, name)
  return vim.iter(M.assignments(lines)):find(function(item)
    return item.name == name
  end)
end

-- Give a constant its value, on the line it has or on a new one below the others.
---@param decl tla.Decl
function M.assign(lines, decl, value)
  local old = find(lines, decl.name)
  if old then
    return splice(lines, old.value_from, old.to, value)
  end
  local operator = #(decl.params or {}) > 0 and "<-" or "="
  local text = ("CONSTANT %s %s %s"):format(decl.name, operator, value)
  local all = M.assignments(lines)
  local after = #all > 0 and all[#all].to[1] or #lines
  -- Lines without a keyword would join this one's section, which is already theirs.
  table.insert(lines, after + 1, text)
end

function M.unassign(lines, name)
  local old = find(lines, name)
  if not old then
    return
  end
  splice(lines, old.from, old.to, "")
  local row = old.from[1]
  local cut = old.from[2] - 1
  lines[row] = lines[row]:sub(1, cut) .. vim.trim(lines[row]:sub(cut + 1))
  local entries = model.parse(lines)
  local entry = entries[row]
  if entry.body ~= "" then
    lines[row] = lines[row]:gsub("%s+$", "")
    return
  end
  if not entry.keyword then
    if not lines[row]:find("%S") then
      table.remove(lines, row)
    end
    return
  end
  -- The keyword stays only for assignments below that rely on it.
  for i = row + 1, #lines do
    if entries[i].keyword then
      break
    elseif entries[i].body ~= "" and not entries[i].disabled then
      lines[row] = lines[row]:gsub("%s+$", "")
      return
    end
  end
  if lines[row]:find("\\*", 1, true) then
    lines[row] = lines[row]:gsub("^%s*%u+%s*", "")
  else
    table.remove(lines, row)
  end
end

-- The constants TLC can treat as symmetric: sets of model values that no other constant singles out.
---@return {name: string, on: boolean}[]
function M.symmetric(lines)
  local all, body = M.assignments(lines), M.symmetry(lines)
  local used = {}
  for _, item in ipairs(all) do
    if item.value ~= item.name then
      for word in item.value:gmatch("[%w_]+") do
        used[word] = (used[word] or 0) + 1
      end
    end
  end
  local found = {}
  for _, item in ipairs(all) do
    local inside = item.operator == "=" and item.value:match("^{([%w_%s,]+)}$")
    local count = 0
    for word in (inside or ""):gmatch("[%w_]+") do
      local free = word:find("%a") and word ~= "TRUE" and word ~= "FALSE" and used[word] == 1
      count = free and count + 1 or -math.huge
    end
    if count > 1 then
      table.insert(found, {
        name = item.name,
        on = body:find("Permutations%(%s*" .. item.name .. "%s*%)") ~= nil,
      })
    end
  end
  return found
end

-- The model's symmetry set, empty when it has none.
---@return string
function M.symmetry(lines)
  local parts = {}
  for _, entry in ipairs(model.parse(lines)) do
    if entry.section == "SYMMETRY" and entry.body ~= "" then
      table.insert(parts, entry.body)
    end
  end
  return table.concat(parts, " ")
end

-- Whether the symmetry set is only made of Permutations(constant), so a switch can rewrite it.
function M.plain_symmetry(lines)
  local rest = M.symmetry(lines):gsub("Permutations%(%s*[%w_]+%s*%)", ""):gsub("\\cup", ""):gsub("\\union", "")
  return not rest:find("%S")
end

-- TLC takes one symmetry set, so all the constants share a line.
function M.toggle_symmetry(lines, name)
  local terms, on = {}, false
  for constant in M.symmetry(lines):gmatch("Permutations%(%s*([%w_]+)%s*%)") do
    if constant == name then
      on = true
    else
      table.insert(terms, ("Permutations(%s)"):format(constant))
    end
  end
  if not on then
    table.insert(terms, ("Permutations(%s)"):format(name))
  end
  local entries, at = model.parse(lines), nil
  for i = #lines, 1, -1 do
    if entries[i].section == "SYMMETRY" and (entries[i].keyword or entries[i].body ~= "") then
      table.remove(lines, i)
      at = i
    end
  end
  if #terms > 0 then
    table.insert(lines, at or #lines + 1, "SYMMETRY " .. table.concat(terms, " \\cup "))
  end
end

-- What the spec and the model disagree on.
---@return {new: tla.Decl[], stale: string[], undefined: string[], off: {line: integer, name: string}[]} `off` has the
--- names the spec lacks among the invariants and properties that are switched off
function Spec:compare(lines)
  local result = { new = {}, stale = {}, undefined = {}, off = {} }
  local assigned = {}
  for _, item in ipairs(M.assignments(lines)) do
    assigned[item.name] = true
    -- A model may also replace a definition, so only names the spec lacks are stale.
    if not self.broken and not index.lookup(self.mod, item.name) then
      table.insert(result.stale, item.name)
    end
  end
  for _, decl in ipairs(self.constants) do
    if not assigned[decl.name] then
      table.insert(result.new, decl)
    end
  end
  if not self.broken then
    for _, entry in ipairs(model.parse(lines)) do
      local names = entry.section and entry.section ~= "CONSTANT" and entry.section ~= "CHECK_DEADLOCK"
      local off = entry.disabled and entry.body:match("^[%a_][%w_]*$")
      if off and off ~= "TRUE" and off ~= "FALSE" and not index.lookup(self.mod, off) then
        table.insert(result.off, { line = entry.line, name = off })
      end
      -- TLC reports what is wrong with an expression.
      if names and not entry.disabled and entry.body:find("^[%w_%s]+$") then
        for name in entry.body:gmatch("[%w_]+") do
          local word = name == "TRUE" or name == "FALSE"
          if not word and not entry.body:find("ENABLED") and not index.lookup(self.mod, name) then
            table.insert(result.undefined, name)
          end
        end
      end
    end
  end
  return result
end

-- A small value for a constant, from how the spec uses it; empty when that doesn't tell.
---@param lines string[] the model, to keep the elements of two sets apart
function Spec:guess(decl, lines)
  local name = decl.name
  if #(decl.params or {}) > 0 then
    return ""
  elseif name == "defaultInitValue" then
    return name -- PlusCal's, meant as a model value
  end
  local text = {}
  for _, mod in ipairs(self.modules) do
    vim.list_extend(text, self.code[mod.path])
  end
  local code = " " .. table.concat(text, " "):gsub("%s+", " ") .. " "
  -- Arrows and brackets that hold a + - < or > of their own.
  for _, pair in ipairs({
    { "|%->", " MAPS " },
    { "<=>", " IFF " },
    { "%->", " TO " },
    { "=>", " IMPLIES " },
    { "~>", " LEADS " },
    { "<<", " ( " },
    { ">>", " ) " },
    { "<%-", " " },
  }) do
    code = code:gsub(pair[1], pair[2])
  end
  local word = "%f[%w_]" .. name .. "%f[^%w_]"
  local function used(patterns)
    return vim.iter(patterns):any(function(pattern)
      return code:find((pattern:gsub("@", function()
        return word
      end))) ~= nil
    end)
  end
  if used({ "@%s*\\in%s+BOOLEAN" }) then
    return "TRUE"
  elseif used({ "@%s*\\subseteq%s+SUBSET", "@%s*\\in%s+SUBSET" }) then
    return "" -- depends on the other set
  elseif
    used({
      "@%s*\\in%s+Nat%f[%W]",
      "@%s*\\in%s+Int%f[%W]",
      "@%s*[<>+*%%-]",
      "[<>+*%%-]=?%s*@",
      "=<%s*@",
      "@%s*=<",
      "@%s*%.%.",
      "%.%.%s*@",
      "@%s*\\[lg]eq%f[%W]",
      "\\[lg]eq%s+@",
      "@%s*\\div",
      "\\div%s+@",
    })
  then
    return "3"
  elseif
    used({
      "\\in%s+@",
      "\\notin%s+@",
      "\\subseteq%s+@",
      "@%s*\\subseteq",
      "SUBSET%s*%(?%s*@",
      "Cardinality%s*%(%s*@",
      "IsFiniteSet%s*%(%s*@",
      "%[%s*@%s*TO ",
      " TO%s+@",
      "\\cup%s+@",
      "@%s*\\cup",
      "\\cap%s+@",
      "@%s*\\cap",
      "@%s*\\X",
      "\\X%s+@",
      "@%s*\\%s",
      "@%s*[=#]%s*{",
      "Seq%s*%(%s*@",
    })
  then
    local letter = name:match("%a"):lower()
    if table.concat(lines, "\n"):find('"' .. letter .. '1"', 1, true) then
      letter = name:lower() -- another set has these already
    end
    return ('{"%s1", "%s2", "%s3"}'):format(letter, letter, letter)
  end
  return ""
end

return M
