-- A language server for TLA+ that runs inside nvim, so the usual LSP keys and completion work.
-- SANY still reports the errors, through nvim-lint.
local M = {}

local index = require("config.tla_index")
local symbols = require("config.tla_symbols")

local Kind = vim.lsp.protocol.CompletionItemKind
-- LazyVim's symbol pickers hide variables and constants, hence fields and properties.
local SYMBOL_KINDS = {
  operator = vim.lsp.protocol.SymbolKind.Function,
  ["function"] = vim.lsp.protocol.SymbolKind.Function,
  variable = vim.lsp.protocol.SymbolKind.Field,
  constant = vim.lsp.protocol.SymbolKind.Property,
  instance = vim.lsp.protocol.SymbolKind.Module,
  theorem = vim.lsp.protocol.SymbolKind.Interface,
  pluscal = vim.lsp.protocol.SymbolKind.Method,
}
local COMPLETION_KINDS = {
  ["function"] = Kind.Value,
  variable = Kind.Variable,
  constant = Kind.Constant,
  parameter = Kind.Variable,
  instance = Kind.Module,
  theorem = Kind.Reference,
  pluscal = Kind.Reference,
}

local function lsp_range(at)
  return { start = { line = at[1], character = at[2] }, ["end"] = { line = at[3], character = at[4] } }
end

local function location(path, at)
  return { uri = vim.uri_from_fname(path), range = lsp_range(at) }
end

local function is_model(path)
  return path:match("%.cfg$") ~= nil
end

local function spec_of(path)
  return (path:gsub("%.cfg$", ".tla"))
end

-- What the request points at.
local function target(params)
  local path = vim.uri_to_fname(params.textDocument.uri)
  local at = { path = path, row = params.position.line, col = params.position.character }
  at.mod = index.parse(spec_of(path))
  at.lines = is_model(path) and index.read(path) or at.mod.lines
  at.line = at.lines[at.row + 1] or ""
  return at
end

-- The mention under the cursor. In code the parser gives up on, the word stands in for it.
---@return tla.Name?
local function mention_at(at)
  local names = is_model(at.path) and index.model_names(at.lines) or at.mod.names
  for _, name in ipairs(names) do
    if index.contains(name.at, at.row, at.col) then
      return name
    end
  end
  local before = at.line:sub(1, at.col):match("[%w_]*$")
  local word = before .. at.line:sub(at.col + 1):match("^[%w_]*")
  local known = symbols.keywords[word] or (is_model(at.path) and symbols.model_keywords[word])
  if word:find("%a") and not known then
    local from = at.col - #before
    if at.mod.error_line then
      return { name = word, at = { at.row, from, at.row, from + #word } }
    end
  end
end

---@return tla.Decl?, tla.Module?
local function resolve(at, mention)
  if is_model(at.path) then
    return index.lookup(at.mod, mention.name)
  end
  return index.resolve(at.mod, mention, mention.at[1], mention.at[2])
end

-- Hover

-- Text of a comment, without its markers and boxes.
local function clean_comment(lines)
  local out = {}
  for _, line in ipairs(lines) do
    line = line:gsub("^%s*%(%*+%)%s*$", "")
    line = line:gsub("^%s*\\%*+", ""):gsub("^%s*%(%*+", ""):gsub("%*+%)%s*$", ""):gsub("^%s*%*+%s", "")
    line = vim.trim(line)
    if line ~= "" and not line:match("^[-=*]+$") then
      table.insert(out, line)
    end
  end
  return table.concat(out, "\n")
end

local function comment_above(lines, row)
  local first = row + 1
  while first > 1 do
    local line = lines[first - 1]
    if line:match("^%s*\\%*") and not line:match("^%s*\\%* %u+ TRANSLATION") then
      first = first - 1
    elseif line:match("%*%)%s*$") and not line:match("^%s*[^%s(*].*%(%*") then
      local open = first - 1
      while open > 1 and not lines[open]:match("^%s*%(%*") do
        open = open - 1
      end
      if not lines[open]:match("^%s*%(%*") then
        break
      end
      first = open
    else
      break
    end
  end
  return clean_comment(vim.list_slice(lines, first, row))
end

-- The standard modules put the comment below the definition.
local function comment_below(lines, row)
  local last = row
  while lines[last + 1] and lines[last + 1]:match("^%s+%(%*") do
    last = last + 1
  end
  return clean_comment(vim.list_slice(lines, row + 1, last))
end

local function describe(decl, mod)
  local standard = vim.startswith(mod.path, index.standard_modules())
  local code = vim.list_slice(mod.lines, decl.node[1] + 1, decl.node[3] + 1)
  if decl.kind == "variable" or decl.kind == "constant" then
    code = { mod.lines[decl.at[1] + 1] }
  elseif decl.kind == "parameter" then
    code = { mod.lines[decl.at[1] + 1] }
  end
  local indent = math.huge
  for _, line in ipairs(code) do
    if line:find("%S") then
      indent = math.min(indent, #line:match("^%s*"))
    end
  end
  for i, line in ipairs(code) do
    code[i] = line:sub(indent + 1)
  end
  if #code > 25 then
    code = vim.list_slice(code, 1, 25)
    table.insert(code, "...")
  end
  local parts = { "```tla\n" .. table.concat(code, "\n") .. "\n```" }
  local comment = ""
  if decl.kind ~= "parameter" then
    comment = standard and comment_below(mod.lines, decl.node[3] + 1) or comment_above(mod.lines, decl.node[1])
  end
  if comment ~= "" then
    -- A code block keeps the ASCII operators in comments from being read as markdown.
    table.insert(parts, "```text\n" .. comment .. "\n```")
  end
  table.insert(parts, ("*%s in %s*"):format(decl.kind, mod.name))
  return table.concat(parts, "\n")
end

local function hover(params)
  local at = target(params)
  local mention = mention_at(at)
  local text
  if mention and mention.module then
    local path = index.module_path(at.mod.path, mention.name)
    if path then
      local names = {}
      local mod = index.parse(path)
      for _, decl in ipairs(mod.decls) do
        if not decl.scope and not decl.private and not vim.list_contains(names, decl.name) then
          table.insert(names, decl.name)
        end
      end
      text = ("**%s**\n\n%s"):format(mod.name, table.concat(names, ", "):gsub("_", "\\_"))
    end
  elseif mention then
    local decl, mod = resolve(at, mention)
    text = decl and describe(decl, mod)
  end
  if not text then
    local word = at.line:sub(1, at.col):match("[%w_]*$") .. at.line:sub(at.col + 1):match("^[%w_]*")
    word = word:gsub("^([WS]F_).*", "%1vars")
    local doc = is_model(at.path) and symbols.model_keywords[word] or symbols.keywords[word]
    local operator = not doc and symbols.at(at.line, at.col)
    if operator then
      word, doc = operator.text, (operator.glyph and operator.glyph .. "  " or "") .. operator.doc
    end
    text = doc and ("```tla\n%s\n```\n```text\n%s\n```"):format(word, doc)
  end
  return text and { contents = { kind = "markdown", value = text } } or vim.NIL
end

-- Definition, references, rename

local function definition(params)
  local at = target(params)
  local mention = mention_at(at)
  if not mention then
    return vim.NIL
  end
  if mention.module then
    local path = index.module_path(at.mod.path, mention.name)
    return path and location(path, { 0, 0, 0, 0 }) or vim.NIL
  end
  local decl, mod = resolve(at, mention)
  return decl and location(mod.path, decl.at) or vim.NIL
end

local function same(a_decl, a_mod, b_decl, b_mod)
  return a_decl.name == b_decl.name and a_mod.path == b_mod.path and vim.deep_equal(a_decl.scope, b_decl.scope)
end

-- Specs or models in a folder, on disk or only in a buffer.
local function files(dir, extension)
  local found = {}
  for name, kind in vim.fs.dir(dir) do
    -- TLC generates the _TTrace_ specs.
    if kind ~= "directory" and name:match("%." .. extension .. "$") and not name:find("_TTrace_", 1, true) then
      found[vim.fs.joinpath(dir, name)] = true
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local path = vim.api.nvim_buf_get_name(buf)
    if vim.api.nvim_buf_is_loaded(buf) and vim.fs.dirname(path) == dir and path:match("%." .. extension .. "$") then
      found[path] = true
    end
  end
  local paths = vim.tbl_keys(found)
  table.sort(paths)
  return paths
end

-- Every mention of a declaration, by file.
---@return table<string, tla.Range[]>
local function mentions(decl, owner, dir)
  local found = {}
  local function collect(path, mod, names, plain)
    for _, name in ipairs(names) do
      if name.name == decl.name and not name.module then
        local other, other_mod
        if plain then
          other, other_mod = index.lookup(mod, name.name)
        else
          other, other_mod = index.resolve(mod, name, name.at[1], name.at[2])
        end
        if other and same(decl, owner, other, other_mod) then
          found[path] = found[path] or {}
          table.insert(found[path], name.at)
        end
      end
    end
  end
  if decl.scope then
    collect(owner.path, owner, owner.names)
    return found
  end
  local specs = files(dir, "tla")
  if not vim.list_contains(specs, owner.path) then
    table.insert(specs, owner.path)
  end
  for _, path in ipairs(specs) do
    local mod = index.parse(path)
    collect(path, mod, mod.names)
  end
  for _, path in ipairs(files(dir, "cfg")) do
    if vim.list_contains(specs, spec_of(path)) then
      collect(path, index.parse(spec_of(path)), index.model_names(index.read(path)), true)
    end
  end
  return found
end

local function references(params)
  local at = target(params)
  local mention = mention_at(at)
  if not mention or mention.module then
    return vim.NIL
  end
  local decl, owner = resolve(at, mention)
  if not decl then
    return vim.NIL
  end
  local out = {}
  for path, ranges in vim.spairs(mentions(decl, owner, vim.fs.dirname(at.path))) do
    for _, range in ipairs(ranges) do
      table.insert(out, location(path, range))
    end
  end
  return out
end

local function highlight(params)
  local at = target(params)
  local mention = not is_model(at.path) and mention_at(at)
  local decl, owner
  if mention and not mention.module then
    decl, owner = resolve(at, mention)
  end
  local out = {}
  for _, name in ipairs(decl and at.mod.names or {}) do
    if name.name == decl.name and not name.module then
      local other, other_mod = index.resolve(at.mod, name, name.at[1], name.at[2])
      if other and same(decl, owner, other, other_mod) then
        table.insert(out, { range = lsp_range(name.at) })
      end
    end
  end
  return out
end

-- A longer or shorter name moves the rest of its line, and with it the first item of an aligned /\ or \/ list.
-- The items below have to move too, or the list means something else.
local function realign(mod, ranges, delta)
  local moved = {} -- by row: how far its start moves
  local function shift(row, col)
    local by = moved[row] or 0
    for _, range in ipairs(ranges) do
      if range[1] == row and range[2] < col then
        by = by + delta
      end
    end
    return by
  end
  for row = 0, #mod.lines - 1 do
    local around
    for _, list in ipairs(mod.lists) do
      if list[1] < row and row <= list[3] then
        if not around or list[1] > around[1] or (list[1] == around[1] and list[2] > around[2]) then
          around = list
        end
      end
    end
    local by = around and mod.lines[row + 1]:find("%S") and shift(around[1], around[2]) or 0
    moved[row] = math.max(by, -#mod.lines[row + 1]:match("^ *"))
  end
  return moved
end

local function apply(lines, edits)
  lines = vim.deepcopy(lines)
  table.sort(edits, function(a, b)
    return a.range.start.character > b.range.start.character
  end)
  for _, edit in ipairs(edits) do
    local row, from, to = edit.range.start.line + 1, edit.range.start.character, edit.range["end"].character
    lines[row] = lines[row]:sub(1, from) .. edit.newText .. lines[row]:sub(to + 1)
  end
  return lines
end

local function structure(lines)
  local parser = vim.treesitter.get_string_parser(table.concat(lines, "\n") .. "\n", "tlaplus")
  return parser:parse()[1]:root():sexpr()
end

local function renamable(params)
  local at = target(params)
  local mention = mention_at(at)
  if not mention then
    error("Nothing to rename here", 0)
  elseif mention.module then
    error("Rename a module by renaming its file", 0)
  end
  local decl, owner = resolve(at, mention)
  if not decl then
    error(("No declaration of %s found"):format(mention.name), 0)
  elseif vim.startswith(owner.path, index.standard_modules()) then
    error(("%s belongs to the standard module %s"):format(decl.name, owner.name), 0)
  end
  return at, mention, decl, owner
end

local function check_name(new, decl, owner, dir)
  if not new:match("^[%w_]+$") or not new:find("%a") or new:match("^[WS]F_") then
    error(("%s is not a TLA+ name"):format(new), 0)
  elseif symbols.keywords[new] then
    error(("%s is a TLA+ keyword"):format(new), 0)
  end
  local function taken(mod, line)
    error(("%s is already used in %s, line %d"):format(new, mod.name, line), 0)
  end
  if decl.scope then
    local other, mod = index.lookup(owner, new)
    if other then
      taken(mod, other.at[1] + 1)
    end
    for _, local_decl in ipairs(owner.decls) do
      local scope = local_decl.scope
      if local_decl.name == new and scope then
        local overlaps = index.contains(decl.scope, scope[1], scope[2])
          or index.contains(scope, decl.scope[1], decl.scope[2])
        if overlaps then
          taken(owner, local_decl.at[1] + 1)
        end
      end
    end
    return
  end
  -- TLA+ has no shadowing: the name must be free wherever the declaration is visible.
  local paths = files(dir, "tla")
  if not vim.list_contains(paths, owner.path) then
    table.insert(paths, owner.path)
  end
  for _, path in ipairs(paths) do
    local mod = index.parse(path)
    local sees = vim.iter(index.reachable(mod)):any(function(other)
      return other.path == owner.path
    end)
    if sees then
      local other, other_mod = index.lookup(mod, new)
      if other then
        taken(other_mod, other.at[1] + 1)
      end
      for _, other_decl in ipairs(mod.decls) do
        if other_decl.name == new then
          taken(mod, other_decl.at[1] + 1)
        end
      end
    end
  end
end

local function rename(params)
  local at, _, decl, owner = renamable(params)
  local new, dir = params.newName, vim.fs.dirname(at.path)
  if new == decl.name then
    return vim.NIL
  end
  check_name(new, decl, owner, dir)
  -- A syntax error can hide a mention, and a half-done rename is worse than none.
  for _, path in ipairs(decl.scope and { owner.path } or files(dir, "tla")) do
    local mod = index.parse(path)
    local text = "\n" .. table.concat(mod.lines, "\n") .. "\n"
    if mod.error_line and text:find("%f[%w_]" .. decl.name .. "%f[^%w_]") then
      error(("Fix the syntax error in %s near line %d first"):format(mod.name, mod.error_line), 0)
    end
  end
  local changes = {}
  for path, ranges in pairs(mentions(decl, owner, dir)) do
    local edits = {}
    for _, range in ipairs(ranges) do
      table.insert(edits, { range = lsp_range(range), newText = new })
    end
    if not is_model(path) then
      local mod = index.parse(path)
      for row, by in pairs(realign(mod, ranges, #new - #decl.name)) do
        if by ~= 0 then
          local at_start = { row, 0, row, math.max(-by, 0) }
          table.insert(edits, { range = lsp_range(at_start), newText = (" "):rep(by) })
        end
      end
      if structure(apply(mod.lines, vim.deepcopy(edits))) ~= structure(mod.lines) then
        error(("This rename would change what %s means; nothing was renamed"):format(mod.name), 0)
      end
    end
    changes[vim.uri_from_fname(path)] = edits
  end
  return { changes = changes }
end

local function prepare_rename(params)
  local _, mention = renamable(params)
  return { range = lsp_range(mention.at), placeholder = mention.name }
end

-- Symbols

local function module_symbols(mod)
  local out, seen = {}, {}
  for _, decl in ipairs(mod.decls) do
    if not decl.scope and not decl.forward and SYMBOL_KINDS[decl.kind] and not seen[decl.name] then
      seen[decl.name] = true
      table.insert(out, decl)
    end
  end
  table.sort(out, function(a, b)
    return a.at[1] < b.at[1] or (a.at[1] == b.at[1] and a.at[2] < b.at[2])
  end)
  return out
end

local function document_symbols(params)
  local path = vim.uri_to_fname(params.textDocument.uri)
  if is_model(path) then
    return {}
  end
  return vim.tbl_map(function(decl)
    return {
      name = decl.name,
      kind = SYMBOL_KINDS[decl.kind],
      range = lsp_range(decl.node),
      selectionRange = lsp_range(decl.at),
    }
  end, module_symbols(index.parse(path)))
end

local function workspace_symbols(params, dir)
  local out, query = {}, params.query:lower()
  for _, path in ipairs(files(dir, "tla")) do
    local mod = index.parse(path)
    for _, decl in ipairs(module_symbols(mod)) do
      if decl.name:lower():find(query, 1, true) then
        table.insert(out, {
          name = decl.name,
          kind = SYMBOL_KINDS[decl.kind],
          location = location(path, decl.at),
          containerName = mod.name,
        })
      end
    end
  end
  return out
end

-- Completion

local function in_comment(at)
  local before = at.line:sub(1, at.col):gsub('"[^"]*"', "")
  if before:find("\\*", 1, true) or before:find('"', 1, true) then
    return true
  end
  if is_model(at.path) then
    return false
  end
  -- PlusCal lives in a comment but is code.
  local depth, pluscal = 0, false
  for i = 1, at.row + 1 do
    local line = i <= at.row and at.lines[i] or before
    for mark in line:gsub("\\%*.*$", ""):gmatch("[(*][*)]") do
      depth = math.max(depth + (mark == "(*" and 1 or mark == "*)" and -1 or 0), 0)
      pluscal = pluscal and depth > 0
    end
    pluscal = pluscal or (depth > 0 and line:find("%-%-%s*%a*%s*algorithm") ~= nil)
  end
  return depth > 0 and not pluscal
end

local function completion_item(decl, mod)
  local params = decl.params and #decl.params > 0 and ("(%s)"):format(table.concat(decl.params, ", ")) or ""
  local takes_arguments = params ~= "" and decl.kind ~= "function"
  return {
    label = decl.name,
    labelDetails = { detail = params, description = mod.name },
    kind = takes_arguments and Kind.Function or COMPLETION_KINDS[decl.kind] or Kind.Value,
    documentation = { kind = "markdown", value = describe(decl, mod) },
  }
end

-- Names bound in the unfinished definition before the cursor, which the parser may not see yet.
local function typed_locals(at)
  local first = at.row + 1
  while first > 1 and not at.lines[first]:match("^[%w_].*==") do
    first = first - 1
  end
  local lines = vim.list_slice(at.lines, first, at.row)
  table.insert(lines, first <= at.row + 1 and at.line:sub(1, at.col) or nil)
  local text = table.concat(lines, "\n")
  local lists = { text:match("^[%w_]+(%b())%s*==") }
  for _, pattern in ipairs({
    "\\[AE]%s+([%w_,%s<>]-)\\in",
    "\\[AE]%s+([%w_,%s]-):",
    "CHOOSE%s+([%w_,%s<>]-)[\\:]",
    "LAMBDA%s+([%w_,%s]-):",
    "[%[{]([%w_,%s<>]-)\\in",
  }) do
    for list in text:gmatch(pattern) do
      table.insert(lists, list)
    end
  end
  local names = {}
  for _, list in ipairs(lists) do
    for name in list:gmatch("[%w_]+") do
      names[name] = name:find("%a") and true or nil
    end
  end
  for name in text:gmatch("%f[%w_]([%w_]+)%s*%b()%s*==") do
    names[name] = true
  end
  for name in text:gmatch("%s([%w_]+)%s*==%f[^=]") do
    names[name] = true
  end
  return vim.tbl_keys(names)
end

local function visible_names(at)
  local items, seen = {}, {}
  local function add(decl, mod)
    if not seen[decl.name] then
      seen[decl.name] = true
      table.insert(items, completion_item(decl, mod))
    end
  end
  if not is_model(at.path) then
    -- A scope ends with its last token, so ignore the spaces typed after it.
    local col = #at.line:sub(1, at.col):gsub("%s+$", "")
    for _, decl in ipairs(at.mod.decls) do
      if decl.scope and index.contains(decl.scope, at.row, col) then
        add(decl, at.mod)
      end
    end
    if at.mod.error_line then
      for _, name in ipairs(typed_locals(at)) do
        if not seen[name] and not index.lookup(at.mod, name) then
          seen[name] = true
          table.insert(items, { label = name, kind = Kind.Variable })
        end
      end
    end
  end
  for i, mod in ipairs(index.reachable(at.mod)) do
    for _, decl in ipairs(mod.decls) do
      if not decl.scope and not decl.forward and (i == 1 or not decl.private) and decl.name:match("^[%w_]+$") then
        add(decl, mod)
      end
    end
  end
  return items
end

local function keyword_items(keywords)
  local items = {}
  for word, doc in vim.spairs(keywords) do
    table.insert(items, { label = word, kind = Kind.Keyword, documentation = doc })
  end
  return items
end

local function module_items(at)
  local items, seen = {}, { [at.mod.name] = true }
  for _, dir in ipairs({ vim.fs.dirname(at.mod.path), index.standard_modules() }) do
    for _, path in ipairs(vim.uv.fs_stat(dir) and files(dir, "tla") or {}) do
      local name = vim.fn.fnamemodify(path, ":t:r")
      if not seen[name] then
        seen[name] = true
        table.insert(items, { label = name, kind = Kind.Module })
      end
    end
  end
  return items
end

local function model_items(at, before)
  if before:match("^%s*%u*$") then
    local items = keyword_items(symbols.model_keywords)
    -- A line without a keyword belongs to the section above it.
    return vim.list_extend(items, visible_names(at))
  end
  if before:match("CHECK_DEADLOCK") then
    return { { label = "TRUE", kind = Kind.Keyword }, { label = "FALSE", kind = Kind.Keyword } }
  end
  return visible_names(at)
end

local function completion(params)
  local at = target(params)
  local before = at.line:sub(1, at.col)
  if in_comment(at) then
    return {}
  end

  local from = before:match("()\\%a*$")
  if from then
    -- Not the end of /\, which is complete.
    if before:sub(from - 1, from - 1) == "/" then
      return {}
    end
    local items = {}
    for _, operator in ipairs(symbols.operators) do
      if operator.text:match("^\\%a+$") then
        table.insert(items, {
          label = operator.text,
          labelDetails = { description = operator.glyph },
          kind = Kind.Operator,
          documentation = operator.doc,
          filterText = operator.text,
          textEdit = { range = lsp_range({ at.row, from - 1, at.row, at.col }), newText = operator.text },
        })
      end
    end
    return items
  end

  local alias = before:match("([%w_]+)%s*!%s*[%w_]*$")
  if alias then
    local decl, owner = index.resolve(at.mod, { name = alias }, at.row, at.col)
    local path = decl and decl.target and index.module_path(owner.path, decl.target)
    if not path then
      return {}
    end
    local items = {}
    local mod = index.parse(path)
    for _, member in ipairs(mod.decls) do
      if not member.scope and not member.forward and (member.kind == "operator" or member.kind == "function") then
        if member.name:match("^[%w_]+$") and not member.private then
          table.insert(items, completion_item(member, mod))
        end
      end
    end
    return items
  end

  -- A record field, or a number.
  if before:match("[^.]%.[%w_]*$") or before:match("%f[%w_]%d[%w_]*$") then
    return {}
  end
  if is_model(at.path) then
    return model_items(at, before)
  end
  local statement = table.concat(vim.list_slice(at.lines, math.max(at.row - 5, 1), at.row), "\n") .. "\n" .. before
  local modules = statement:match("%f[%w]EXTENDS%s+([%w_,%s]*)$")
  if
    statement:match("%f[%w]INSTANCE%s+[%w_]*$")
    or (modules and (modules .. "x"):gsub("%s*,%s*", ","):match("^[%w_,]*$"))
  then
    return module_items(at)
  end
  return vim.list_extend(visible_names(at), keyword_items(symbols.keywords))
end

-- Server

local capabilities = {
  positionEncoding = "utf-8",
  textDocumentSync = { openClose = false, change = 0 }, -- the index reads the buffers itself
  completionProvider = { triggerCharacters = { "\\", "!" } },
  hoverProvider = true,
  definitionProvider = true,
  referencesProvider = true,
  documentHighlightProvider = true,
  documentSymbolProvider = true,
  workspaceSymbolProvider = true,
  renameProvider = { prepareProvider = true },
}

local handlers = {
  ["textDocument/completion"] = completion,
  ["textDocument/hover"] = hover,
  ["textDocument/definition"] = definition,
  ["textDocument/references"] = references,
  ["textDocument/documentHighlight"] = highlight,
  ["textDocument/documentSymbol"] = document_symbols,
  ["textDocument/prepareRename"] = prepare_rename,
  ["textDocument/rename"] = rename,
  ["workspace/symbol"] = workspace_symbols,
}

local function server(root)
  return function(dispatchers)
    local closing, id = false, 0
    local function close()
      if not closing then
        closing = true
        dispatchers.on_exit(0, 0)
      end
    end
    return {
      request = function(method, params, callback, notify_reply)
        id = id + 1
        local this = id
        local function reply(err, result)
          vim.schedule(function()
            if notify_reply then
              notify_reply(this)
            end
            callback(err, result)
          end)
        end
        if method == "initialize" then
          reply(nil, { capabilities = capabilities, serverInfo = { name = "tla" } })
        elseif method == "shutdown" then
          reply(nil, vim.NIL)
        elseif handlers[method] then
          local ok, result = index.batch(handlers[method], params, root)
          if ok then
            reply(nil, result)
          else
            reply({ code = vim.lsp.protocol.ErrorCodes.RequestFailed or -32803, message = tostring(result) })
          end
        else
          reply({ code = -32601, message = "Not supported: " .. method })
        end
        return true, this
      end,
      notify = function(method)
        if method == "exit" then
          close()
        end
        return true
      end,
      is_closing = function()
        return closing
      end,
      terminate = close,
    }
  end
end

function M.start(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  if path == "" or vim.bo[buf].buftype ~= "" then
    return
  end
  local root = vim.fs.dirname(path)
  vim.lsp.start({ name = "tla", cmd = server(root), root_dir = root }, { bufnr = buf })
end

return M
