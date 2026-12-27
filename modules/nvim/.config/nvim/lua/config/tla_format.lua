-- Formats a spec with tlafmt, and types it as a PDF with TLATeX.
local M = {}

local binary = vim.fn.expand("~/.local/share/tla/tlafmt") -- from modules/tla/install.sh

local LINES = { header_line = true, double_line = true, single_line = true }

-- What a spec says, apart from its layout: the syntax tree with its names, and the text of the comments.
-- nil when it doesn't parse.
local function meaning(lines)
  local source = table.concat(lines, "\n") .. "\n"
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "tlaplus")
  local root = ok and parser and parser:parse()[1]:root()
  if not root or root:has_error() then
    return
  end
  local tree, comments = {}, {}
  local function visit(node)
    local kind = node:type()
    if kind == "comment" or kind == "block_comment" then
      table.insert(comments, (vim.treesitter.get_node_text(node, source):gsub("%s+", "")))
      return
    end
    if not node:named() then
      -- Operators have a named node each, the same for every spelling: \cup and \union, # and /=.
      if kind:match("^[%w_]") then
        table.insert(tree, kind)
      end
      return
    end
    table.insert(tree, "(" .. kind)
    local text = vim.treesitter.get_node_text(node, source)
    if kind == "string" or (node:child_count() == 0 and text:match("^[%w_]")) then
      table.insert(tree, text)
    end
    for child in node:iter_children() do
      if not LINES[child:type()] then
        visit(child)
      end
    end
    table.insert(tree, ")")
  end
  visit(root)
  return table.concat(tree, " ") .. "\n" .. table.concat(comments, "\n")
end

-- For conform.nvim. Alignment has meaning in TLA+, so a result that says something else is dropped.
function M.format(_, _, lines, callback)
  local before = meaning(lines)
  -- Leave half-written specs alone, and PlusCal translations, which carry a checksum.
  if not before or table.concat(lines, "\n"):find("\\* BEGIN TRANSLATION", 1, true) then
    return callback(nil, lines)
  end
  local function reject(reason)
    vim.notify(reason, vim.log.levels.WARN, { title = "Not formatted" })
    callback(nil, lines)
  end
  local result = vim
    .system({ binary, "--stdin" }, { stdin = table.concat(lines, "\n") .. "\n", text = true })
    :wait(2000)
  if result.code ~= 0 then
    return reject("tlafmt: " .. vim.trim(result.stderr or "failed"))
  end
  local out = vim.split((result.stdout:gsub("\n+$", "")), "\n")
  if meaning(out) ~= before then
    return reject("tlafmt would change what this spec means")
  end
  callback(nil, out)
end

function M.available()
  return vim.fn.executable(binary) == 1
end

-- Make a PDF of the buffer outside the project and open it.
function M.pdf(java)
  local latex = vim.fn.exepath("pdflatex")
  latex = latex ~= "" and latex or "/Library/TeX/texbin/pdflatex"
  if vim.fn.executable(latex) == 0 then
    return vim.notify("pdflatex not found", vim.log.levels.ERROR, { title = "TLA+ PDF" })
  end
  local name = vim.fn.expand("%:t:r")
  local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "tla", "pdf")
  vim.fn.mkdir(dir, "p")
  local pdf = vim.fs.joinpath(dir, name .. ".pdf")
  vim.fn.delete(pdf)
  vim.fn.writefile(vim.api.nvim_buf_get_lines(0, 0, -1, false), vim.fs.joinpath(dir, name .. ".tla"))
  vim.system(
    java("tla2tex.TLA", "-shade", "-latexCommand", latex, name .. ".tla"),
    { cwd = dir, text = true, stdin = "", timeout = 60000 },
    vim.schedule_wrap(function(result)
      if vim.uv.fs_stat(pdf) then
        vim.ui.open(pdf)
      else
        local message = vim.trim(result.stdout .. result.stderr)
        vim.notify(message ~= "" and message or "No PDF made", vim.log.levels.ERROR, { title = "TLA+ PDF" })
      end
    end)
  )
end

return M
