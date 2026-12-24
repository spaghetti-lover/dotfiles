-- TLA+ through tla2tools.jar, which modules/tla/install.sh downloads.
local M = {}

local jar = vim.fn.expand("~/.local/share/tla/tla2tools.jar")
local pcal_ns = vim.api.nvim_create_namespace("pcal")

local function java(...)
  return { "java", "-XX:+UseParallelGC", "-cp", jar, ... }
end

local function ready()
  local missing = vim.fn.executable("java") == 0 and "java" or not vim.uv.fs_stat(jar) and jar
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
    cmd = "java",
    args = vim.list_slice(java("tla2sany.SANY"), 2),
    cwd = vim.fs.dirname(path), -- where SANY looks for extended modules
    stream = "both",
    ignore_exitcode = true,
    condition = function()
      return vim.fn.executable("java") == 1 and vim.uv.fs_stat(jar) ~= nil
    end,
    parser = function(output)
      return M.parse_sany(output, vim.fn.fnamemodify(path, ":t:r"))
    end,
  }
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

function M.edit_config()
  local cfg = vim.fn.expand("%:p:r") .. ".cfg"
  vim.cmd.split(vim.fn.fnameescape(cfg))
  if not vim.uv.fs_stat(cfg) and vim.api.nvim_buf_line_count(0) == 1 and vim.fn.getline(1) == "" then
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "SPECIFICATION Spec", "\\* CONSTANT N = 3", "\\* INVARIANT TypeOK" })
  end
end

function M.check()
  if not ready() then
    return
  end
  vim.cmd("silent update")
  local spec = vim.fn.expand("%:p")
  local cfg = vim.fn.expand("%:p:r") .. ".cfg"
  if not vim.uv.fs_stat(cfg) then
    vim.notify("No model yet: edit and save this .cfg, then check again", vim.log.levels.WARN, { title = "TLC" })
    return M.edit_config()
  end
  -- Keep TLC's states out of the project; one directory per spec, because -cleanup empties it.
  local states = vim.fs.joinpath(vim.fn.stdpath("cache"), "tlc", vim.fn.sha256(spec):sub(1, 16))
  vim.fn.mkdir(states, "p")
  Snacks.terminal.open(
    java("tlc2.TLC", "-workers", "auto", "-cleanup", "-metadir", states, "-config", cfg, spec),
    { cwd = vim.fs.dirname(spec), interactive = false, win = { position = "bottom" } }
  )
end

return M
