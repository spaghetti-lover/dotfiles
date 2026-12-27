-- Go to definition for TLA+, through 'tagfunc': the spec, the modules it uses, then the standard modules.
local M = {}

local jar = vim.fn.expand("~/.local/share/tla/tla2tools.jar")

-- The standard modules live in the jar; keep a readable copy.
local function standard_modules()
  local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "tla")
  local modules = vim.fs.joinpath(dir, "tla2sany", "StandardModules")
  if not vim.uv.fs_stat(modules) and vim.uv.fs_stat(jar) then
    vim.system({ "unzip", "-oq", jar, "tla2sany/StandardModules/*.tla", "-d", dir }):wait()
  end
  return modules
end

local function read(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  return vim.fn.readfile(path)
end

local function definition(lines, name)
  local declaring = false
  for i, line in ipairs(lines) do
    local code = line:gsub("\\%*.*$", "")
    local rest = code:match("^%s*LOCAL%s+(.*)") or code:match("%f[%w]LET%s+(.*)") or vim.trim(code)
    local after = rest:match("^" .. name .. "%f[^%w_](.*)")
    if after and (after:match("^%s*==") or after:match("^%s*%b()%s*==") or after:match("^%s*%b[]%s*==")) then
      return i
    end
    local declared = code:match("^%s*VARIABLES?%f[^%w_](.*)") or code:match("^%s*CONSTANTS?%f[^%w_](.*)")
    if declared or declaring then
      declared = declared or code
      if declared:find("%f[%w_]" .. name .. "%f[^%w_]") then
        return i
      end
      -- A declaration goes on after a comma, or when its keyword stands alone.
      declaring = vim.trim(declared) == "" or declared:match(",%s*$") ~= nil
    end
  end
end

local function used_modules(lines)
  local names = {}
  local text = table.concat(lines, "\n"):gsub("\\%*[^\n]*", "")
  for list in text:gmatch("%f[%w]EXTENDS%s+([%w_]+[%w_,%s]*)") do
    -- Names go on only after a comma.
    for name, comma in list:gmatch("([%w_]+)%s*(,?)") do
      table.insert(names, name)
      if comma == "" then
        break
      end
    end
  end
  for name in text:gmatch("%f[%w]INSTANCE%s+([%w_]+)") do
    table.insert(names, name)
  end
  return names
end

function M.find(name)
  local start = vim.api.nvim_buf_get_name(0)
  local dirs = { vim.fs.dirname(start), standard_modules() }
  local queue, seen = { start }, { [vim.fn.fnamemodify(start, ":t:r")] = true }
  while #queue > 0 do
    local path = table.remove(queue, 1)
    local lines = read(path)
    local line = vim.fn.fnamemodify(path, ":t:r") == name and 1 or definition(lines, name)
    if line then
      return { name = name, filename = path, cmd = tostring(line) }
    end
    for _, module in ipairs(used_modules(lines)) do
      if not seen[module] then
        seen[module] = true
        for _, dir in ipairs(dirs) do
          local file = vim.fs.joinpath(dir, module .. ".tla")
          if vim.uv.fs_stat(file) then
            table.insert(queue, file)
            break
          end
        end
      end
    end
  end
end

function M.tagfunc(pattern)
  local name = pattern:match("[%w_]+")
  return name and { M.find(name) } or {}
end

return M
