-- What a TLA+ module declares and mentions, and which declaration a name belongs to.
-- Reads buffers, so unsaved changes count. Rows and columns are 0-based bytes.
local M = {}

local model = require("config.tla_model")
local jar = vim.fn.expand("~/.local/share/tla/tla2tools.jar")

---@class tla.Range
---@field [1] integer start row
---@field [2] integer start column
---@field [3] integer end row
---@field [4] integer end column, exclusive

---@class tla.Decl
---@field name string
---@field kind "operator"|"function"|"variable"|"constant"|"parameter"|"instance"|"theorem"|"pluscal"
---@field at tla.Range the name
---@field node tla.Range the whole declaration
---@field scope? tla.Range where the name is visible; nil for the whole module
---@field params? string[]
---@field target? string module of an instance
---@field private? boolean LOCAL
---@field forward? boolean RECURSIVE, before the definition
---@field value? boolean surely not a formula: a number, a set, a record...
---@field alias? string the only name in the body

---@class tla.Name
---@field name string
---@field at tla.Range
---@field module? boolean the name of a module
---@field chain? string[] instances before it: A!B!name
---@field via? string module whose name an INSTANCE substitutes

---@class tla.Module
---@field path string
---@field name string
---@field lines string[]
---@field decls tla.Decl[]
---@field by_name table<string, tla.Decl[]>
---@field names tla.Name[] every mention, declarations included
---@field lists tla.Range[] /\ and \/ lists over several lines
---@field imports {name: string, private?: boolean, extends?: boolean}[]
---@field error_line? integer 1-based

-- The standard modules live in the jar; keep a readable copy.
function M.standard_modules()
  local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "tla")
  local modules = vim.fs.joinpath(dir, "tla2sany", "StandardModules")
  if not vim.uv.fs_stat(modules) and vim.uv.fs_stat(jar) then
    vim.system({ "unzip", "-oq", jar, "tla2sany/StandardModules/*.tla", "-d", dir }):wait()
  end
  return modules
end

local function loaded_buffer(path)
  local buf = vim.fn.bufnr("^" .. vim.fn.escape(path, "*?[]{}\\,") .. "$")
  return buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) and buf or nil
end

function M.read(path)
  local buf = loaded_buffer(path)
  if buf then
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  return vim.uv.fs_stat(path) and vim.fn.readfile(path) or {}
end

function M.contains(range, row, col)
  local after_start = row > range[1] or (row == range[1] and col >= range[2])
  return after_start and (row < range[3] or (row == range[3] and col <= range[4]))
end

local PARAMETER_PARENTS = {
  choose = true,
  lambda = true,
  unbounded_quantification = true,
  pcal_with = true,
}
local NUMBER_SETS = { nat_number_set = true, int_number_set = true, real_number_set = true }

local VALUES = {
  nat_number = true,
  real_number = true,
  string = true,
  finite_set_literal = true,
  set_filter = true,
  set_map = true,
  set_of_functions = true,
  set_of_records = true,
  tuple_literal = true,
  record_literal = true,
  function_literal = true,
  except = true,
}
local VALUE_OPERATORS = {}
for operator in
  ([[+ - * / ^ % .. \div \cup \union \cap \intersect \ \o \circ \X \times :> @@ SUBSET UNION DOMAIN]]):gmatch("%S+")
do
  VALUE_OPERATORS[operator] = true
end

-- What a definition's body is, as far as its outermost operator tells.
---@return {value?: boolean, alias?: string}
local function shape(node, source)
  while node do
    local kind = node:type()
    if kind == "parentheses" then
      node = node:named_child(0)
    elseif kind == "if_then_else" then
      node = node:field("then")[1]
    elseif kind == "let_in" then
      node = node:field("expression")[1]
    elseif kind == "identifier_ref" then
      return { alias = vim.treesitter.get_node_text(node, source) }
    else
      local symbol = kind:find("^bound_%a+_op$") and node:field("symbol")[1]
      local operator = symbol and vim.treesitter.get_node_text(symbol, source)
      return { value = VALUES[kind] or VALUE_OPERATORS[operator] or nil }
    end
  end
  return {}
end

local function walk(mod, root, source)
  local function text(node)
    return vim.treesitter.get_node_text(node, source)
  end
  -- A list, and what ends with one, runs to the start of the next token; leave out those blank lines.
  local function range(node)
    local at = { node:range() }
    while at[3] > at[1] and not (mod.lines[at[3] + 1] or ""):sub(1, at[4]):find("%S") do
      at[3] = at[3] - 1
      at[4] = #mod.lines[at[3] + 1]
    end
    return at
  end
  local function mention(node, extra)
    table.insert(mod.names, vim.tbl_extend("error", { name = text(node), at = range(node) }, extra or {}))
  end
  local function declare(node, kind, whole, scope, extra)
    mention(node)
    table.insert(
      mod.decls,
      vim.tbl_extend("error", {
        name = text(node),
        kind = kind,
        at = range(node),
        node = range(whole),
        scope = scope and range(scope),
      }, extra or {})
    )
  end

  -- An identifier, `Op(_)`, or a tuple of identifiers.
  local function declare_names(node, kind, whole, scope)
    if node:type() == "identifier" then
      declare(node, kind, whole, scope)
    elseif node:type() == "operator_declaration" then
      local name = node:field("name")[1]
      if name then
        -- The field also covers the parentheses and commas.
        local params = vim.tbl_filter(function(param)
          return not param:find("^[(),]$")
        end, vim.tbl_map(text, node:field("parameter")))
        declare(name, kind, whole, scope, { params = params })
      end
    elseif node:type() == "tuple_of_identifiers" then
      for child in node:iter_children() do
        if child:type() == "identifier" then
          declare(child, kind, whole, scope)
        end
      end
    end
  end

  local visit
  local function visit_children(node, scope, private)
    for child in node:iter_children() do
      if child:named() then
        visit(child, scope, private)
      end
    end
  end

  -- `scope` is the LET or inner module around the node; `private` is set right below LOCAL.
  function visit(node, scope, private)
    local kind = node:type()
    local parent = node:parent()
    local parent_kind = parent and parent:type()

    if kind == "local_definition" then
      return visit_children(node, scope, true)
    elseif kind == "extends" then
      for child in node:iter_children() do
        if child:type() == "identifier_ref" then
          mention(child, { module = true })
          table.insert(mod.imports, { name = text(child), extends = true })
        end
      end
      return
    elseif kind == "module" then
      if parent_kind == "module" then
        scope = node
      end
    elseif kind == "let_in" then
      scope = node
    elseif kind == "instance" then
      local target
      for child in node:iter_children() do
        if child:type() == "identifier_ref" and not target then
          target = text(child)
          mention(child, { module = true })
        elseif child:type() == "substitution" then
          local replaced = child:named_child(0)
          if replaced and replaced:type() == "identifier_ref" then
            mention(replaced, { via = target })
          end
          for i = 1, child:named_child_count() - 1 do
            visit(child:named_child(i), scope)
          end
        end
      end
      if target and parent_kind ~= "module_definition" then
        table.insert(mod.imports, { name = target, private = private })
      end
      return
    elseif kind == "operator_definition" or kind == "function_definition" or kind == "module_definition" then
      local kinds =
        { operator_definition = "operator", function_definition = "function", module_definition = "instance" }
      local extra = { private = private, params = {} }
      for _, param in ipairs(node:field("parameter")) do
        table.insert(extra.params, text(param))
        declare_names(param, "parameter", node, node)
      end
      if kind == "module_definition" then
        local instance = node:field("definition")[1]
        local target = instance and instance:named_child(0)
        extra.target = target and text(target)
      end
      if kind == "operator_definition" then
        extra = vim.tbl_extend("error", extra, shape(node:field("definition")[1], source))
      end
      local name = node:field("name")[1]
      if name then
        declare(name, kinds[kind], node, scope, extra)
      end
      for child, field in node:iter_children() do
        if child:named() and field ~= "name" and field ~= "parameter" then
          visit(child, scope)
        end
      end
      return
    elseif kind == "recursive_declaration" then
      for child in node:iter_children() do
        local name = child:type() == "operator_declaration" and child:field("name")[1] or child
        if name:type() == "identifier" then
          declare(name, "operator", node, scope, { forward = true })
        end
      end
      return
    elseif kind == "variable_declaration" or kind == "constant_declaration" then
      for child in node:iter_children() do
        declare_names(child, kind == "variable_declaration" and "variable" or "constant", node, scope)
      end
      return
    elseif kind == "quantifier_bound" then
      for _, intro in ipairs(node:field("intro")) do
        declare_names(intro, "parameter", node, parent)
      end
    elseif PARAMETER_PARENTS[kind] then
      for child in node:iter_children() do
        declare_names(child, "parameter", node, node)
      end
    elseif kind == "new" then
      local around = parent
      while around and not (around:type() == "theorem" or around:type():find("proof")) do
        around = around:parent()
      end
      for child in node:iter_children() do
        declare_names(child, "parameter", node, around or parent)
      end
    elseif kind == "theorem" or kind == "assumption" then
      local name = node:field("name")[1]
      if name then
        declare(name, "theorem", node, scope)
      end
    elseif kind == "prefixed_op" then
      local chain = {}
      local prefix = node:field("prefix")[1]
      for component in (prefix or node):iter_children() do
        if prefix and component:type() == "subexpr_component" then
          local name = component:named_child(0)
          if name and name:type() == "bound_op" then
            for i = 1, name:named_child_count() - 1 do
              visit(name:named_child(i), scope)
            end
            name = name:field("name")[1]
          end
          if name and name:type() == "identifier_ref" then
            mention(name, #chain > 0 and { chain = vim.deepcopy(chain) } or nil)
            table.insert(chain, text(name))
          end
        end
      end
      local op = node:field("op")[1]
      if op and op:type() == "bound_op" then
        for child, field in op:iter_children() do
          if child:named() and field ~= "name" then
            visit(child, scope)
          end
        end
        op = op:field("name")[1]
      end
      if op and op:type() == "identifier_ref" then
        mention(op, #chain > 0 and { chain = chain } or nil)
      end
      return
    elseif kind == "record_value" then
      -- Only the record is a name; what follows the dot is a field.
      if node:named_child(0) then
        visit(node:named_child(0), scope)
      end
      return
    elseif kind == "except_update_record_field" then
      return
    elseif kind == "conj_list" or kind == "disj_list" then
      local list = range(node)
      if list[3] > list[1] then
        table.insert(mod.lists, list)
      end
    elseif kind == "identifier_ref" or NUMBER_SETS[kind] then
      mention(node)
    elseif kind == "pcal_var_decl" or kind == "pcal_proc_var_decl" then
      -- The translation declares these for the whole module.
      local name = node:named_child(0)
      if name then
        declare(name, "variable", node)
      end
    elseif kind == "pcal_macro" then
      local head = node:named_child(0)
      for _, param in ipairs(head and head:field("parameter") or {}) do
        declare(param, "parameter", head, node)
      end
    elseif kind == "pcal_macro_decl" or kind == "pcal_proc_decl" or kind == "pcal_process" then
      local name = node:field("name")[1]
      if name then
        declare(name, "pluscal", node)
      end
    elseif kind == "pcal_macro_call" or kind == "pcal_goto" then
      local name = node:field("name")[1] or node:field("statement")[1]
      if name then
        mention(name)
      end
    elseif kind == "pcal_algorithm_body" then
      for _, label in ipairs(node:field("label")) do
        declare(label, "pluscal", label)
      end
    end
    visit_children(node, scope)
  end
  visit(root)
end

local function first_error(node)
  if node:type() == "ERROR" or node:missing() then
    return (node:range()) + 1
  end
  for child in node:iter_children() do
    if child:has_error() or child:missing() then
      return first_error(child)
    end
  end
  return (node:range()) + 1
end

-- Half-written code can hide declarations from the parser, so find the rest by their text.
local function scan(mod)
  local known, mentioned = {}, {}
  for _, decl in ipairs(mod.decls) do
    known[decl.name] = true
  end
  for _, name in ipairs(mod.names) do
    mentioned[name.at[1] .. ":" .. name.at[2]] = true
  end
  local depth, declaring = 0, nil
  for i, line in ipairs(mod.lines) do
    local code = depth > 0 and "" or line:gsub("\\%*.*$", ""):gsub("%(%*.*$", "")
    for mark in line:gmatch("[(*][*)]") do
      depth = math.max(depth + (mark == "(*" and 1 or mark == "*)" and -1 or 0), 0)
    end
    local function add(name, col, kind, params, private)
      if known[name] or not name:find("%a") then
        return
      end
      known[name] = true
      local at = { i - 1, col, i - 1, col + #name }
      table.insert(mod.decls, {
        name = name,
        kind = kind,
        at = at,
        node = { i - 1, 0, i - 1, #line },
        params = params,
        private = private,
      })
      if not mentioned[at[1] .. ":" .. at[2]] then
        table.insert(mod.names, { name = name, at = at })
      end
    end
    local start = code:match("^LOCAL%s+()") or 1
    local name, rest = code:match("^([%w_]+)%s*(.*)", start)
    local args = rest and rest:match("^(%b())%s*==[^=]")
    if name and (args or (rest .. " "):match("^==[^=]") or (rest .. " "):match("^%b[]%s*==[^=]")) then
      add(name, start - 1, rest:sub(1, 1) == "[" and "function" or "operator", {
        args and vim.trim(args:sub(2, -2)),
      }, start > 1)
      declaring = nil
    else
      local kind = code:match("^%s*VARIABLES?%f[^%w_]") and "variable"
        or code:match("^%s*CONSTANTS?%f[^%w_]") and "constant"
      local from = kind and code:match("^%s*%u+()") or 1
      kind = kind or declaring
      if kind and vim.trim(code) ~= "" then
        for col, word in
          code
            :sub(from)
            :gsub("%b()", function(s)
              return (" "):rep(#s)
            end)
            :gmatch("()([%w_]+)")
        do
          add(word, from + col - 2, kind)
        end
        -- A declaration goes on after a comma, or when its keyword stands alone.
        local tail = vim.trim(code:sub(from))
        declaring = (tail == "" or tail:match(",$")) and kind or nil
      end
    end
  end
end

local cache = {} ---@type table<string, {stamp: string, module: tla.Module}>

---@return tla.Module
function M.parse(path)
  local buf = loaded_buffer(path)
  local stat = not buf and vim.uv.fs_stat(path)
  local stamp = buf and ("%d:%d"):format(buf, vim.api.nvim_buf_get_changedtick(buf))
    or stat and ("%d.%d:%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size)
    or "missing"
  local hit = cache[path]
  if hit and hit.stamp == stamp then
    return hit.module
  end
  local mod = {
    path = path,
    name = vim.fn.fnamemodify(path, ":t:r"),
    lines = M.read(path),
    decls = {},
    names = {},
    lists = {},
    imports = {},
  }
  local source = buf or table.concat(mod.lines, "\n") .. "\n"
  local ok, parser = pcall(buf and vim.treesitter.get_parser or vim.treesitter.get_string_parser, source, "tlaplus")
  local tree = ok and parser and parser:parse()[1]
  if tree then
    walk(mod, tree:root(), source)
  end
  if not tree or tree:root():has_error() then
    mod.error_line = tree and first_error(tree:root()) or 1
    scan(mod)
  end
  mod.by_name = vim.defaulttable()
  for _, decl in ipairs(mod.decls) do
    table.insert(mod.by_name[decl.name], decl)
  end
  cache[path] = { stamp = stamp, module = mod }
  return mod
end

---@return string?
function M.module_path(from, name)
  for _, dir in ipairs({ vim.fs.dirname(from), M.standard_modules() }) do
    local path = vim.fs.joinpath(dir, name .. ".tla")
    if vim.uv.fs_stat(path) or loaded_buffer(path) then
      return path
    end
  end
end

local memo ---@type table<string, tla.Module[]>?

-- Run `fn` with the promise that no file changes meanwhile, so imports are followed only once.
function M.batch(fn, ...)
  memo = {}
  local result = vim.F.pack_len(pcall(fn, ...))
  memo = nil
  return vim.F.unpack_len(result)
end

-- The module and those whose definitions it can use without a prefix, nearest first.
---@return tla.Module[]
function M.reachable(mod)
  if memo and memo[mod.path] then
    return memo[mod.path]
  end
  local queue, seen, at = { mod }, { [mod.path] = true }, 1
  while queue[at] do
    for _, import in ipairs(queue[at].imports) do
      local path = (at == 1 or not import.private) and M.module_path(queue[at].path, import.name)
      if path and not seen[path] then
        seen[path] = true
        table.insert(queue, M.parse(path))
      end
    end
    at = at + 1
  end
  if memo then
    memo[mod.path] = queue
  end
  return queue
end

---@return tla.Decl?, tla.Module?
function M.lookup(mod, name)
  for i, other in ipairs(M.reachable(mod)) do
    local found
    for _, decl in ipairs(rawget(other.by_name, name) or {}) do
      if not decl.scope and (i == 1 or not decl.private) then
        if not found or (found.forward and not decl.forward) then
          found = decl
        end
      end
    end
    if found then
      return found, other
    end
  end
end

---@param mention {name: string, chain?: string[], via?: string}
---@return tla.Decl?, tla.Module?
function M.resolve(mod, mention, row, col)
  local target = mod
  if mention.via then
    local path = M.module_path(mod.path, mention.via)
    if not path then
      return
    end
    return M.lookup(M.parse(path), mention.name)
  end
  for i, alias in ipairs(mention.chain or {}) do
    local decl, owner = M.resolve(target, { name = alias }, i == 1 and row or -1, col)
    local path = decl and decl.target and M.module_path(owner.path, decl.target)
    if not path then
      return
    end
    target = M.parse(path)
  end
  if mention.chain then
    return M.lookup(target, mention.name)
  end
  local found
  for _, decl in ipairs(rawget(mod.by_name, mention.name) or {}) do
    if decl.scope and M.contains(decl.scope, row, col) then
      local inner = not found or M.contains(found.scope, decl.scope[1], decl.scope[2])
      if inner and not (found and decl.forward) then
        found = decl
      end
    end
  end
  if found then
    return found, mod
  end
  return M.lookup(mod, mention.name)
end

-- Names of the spec that a model (.cfg) mentions.
---@return tla.Name[]
function M.model_names(lines)
  local names = {}
  for _, item in ipairs(model.mentions(lines)) do
    local row = item.line - 1
    if item.name then
      table.insert(names, { name = item.name, at = { row, item.col, row, item.col + #item.name } })
    else
      -- An expression: parse it as a definition to leave out its bound names, fields and strings.
      local source = ("---- MODULE M ----\ne ==\n%s\n====\n"):format(item.expr)
      local ok, parser = pcall(vim.treesitter.get_string_parser, source, "tlaplus")
      if ok and parser then
        local mod = { lines = vim.split(source, "\n"), decls = {}, names = {}, lists = {}, imports = {} }
        walk(mod, parser:parse()[1]:root(), source)
        for _, name in ipairs(mod.names) do
          local bound = vim.iter(mod.decls):any(function(decl)
            return decl.name == name.name
          end)
          if name.at[1] == 2 and not bound then
            name.at = { row, item.col + name.at[2], row, item.col + name.at[4] }
            table.insert(names, name)
          end
        end
      end
    end
  end
  return names
end

return M
