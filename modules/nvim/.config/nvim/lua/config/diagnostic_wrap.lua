-- Shows every diagnostic in full below its line, wrapped to the window.
-- Follows 'wrap' (<leader>uw): without it they are one-line text at the end of the line.
-- Neovim's own virtual_lines never wraps: long messages run off the right edge.
local M = {}

local ns = vim.api.nvim_create_namespace("diagnostic_wrap")
local PREFIX = "● "

local highlights = {
  [vim.diagnostic.severity.ERROR] = "DiagnosticVirtualLinesError",
  [vim.diagnostic.severity.WARN] = "DiagnosticVirtualLinesWarn",
  [vim.diagnostic.severity.INFO] = "DiagnosticVirtualLinesInfo",
  [vim.diagnostic.severity.HINT] = "DiagnosticVirtualLinesHint",
}

local function wrap(text, width)
  local lines = {}
  for _, paragraph in ipairs(vim.split(text:gsub("\r", ""):gsub("\t", "  "), "\n", { trimempty = true })) do
    local line = paragraph:match("^%s*")
    local empty = true
    for word in paragraph:gmatch("%S+") do
      local joined = empty and line .. word or line .. " " .. word
      if not empty and vim.fn.strdisplaywidth(joined) > width then
        table.insert(lines, line)
        joined = word
      end
      -- a single word wider than the window
      while vim.fn.strdisplaywidth(joined) > width do
        local count = vim.fn.strchars(joined)
        while count > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(joined, 0, count)) > width do
          count = count - 1
        end
        table.insert(lines, vim.fn.strcharpart(joined, 0, count))
        joined = vim.fn.strcharpart(joined, count)
      end
      line, empty = joined, false
    end
    table.insert(lines, line)
  end
  return lines
end

-- A buffer's virtual lines are shared by all its windows, so fit the narrowest.
local function buf_text_width(buf)
  local width
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local info = vim.fn.getwininfo(win)[1]
    width = math.min(width or math.huge, info.width - info.textoff)
  end
  return width
end

-- Likewise one window with 'wrap' is enough to wrap them.
function M.is_wrapped(buf)
  return vim.iter(vim.fn.win_findbuf(buf)):any(function(win)
    return vim.wo[win].wrap
  end)
end

local function render(buf)
  if not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local text_width = buf_text_width(buf)
  if not text_width or not M.is_wrapped(buf) or not vim.diagnostic.is_enabled({ bufnr = buf }) then
    return
  end

  local by_line = {}
  local last = vim.api.nvim_buf_line_count(buf) - 1
  for _, diagnostic in ipairs(vim.diagnostic.get(buf)) do
    local lnum = math.min(diagnostic.lnum, last)
    by_line[lnum] = by_line[lnum] or {}
    table.insert(by_line[lnum], diagnostic)
  end

  local prefix_width = vim.fn.strdisplaywidth(PREFIX)
  for lnum, diagnostics in pairs(by_line) do
    table.sort(diagnostics, function(a, b)
      if a.severity ~= b.severity then
        return a.severity < b.severity
      end
      return a.col < b.col
    end)

    local indent = vim.api.nvim_buf_call(buf, function()
      return vim.fn.indent(lnum + 1)
    end)
    indent = math.min(indent, math.floor(text_width / 3))
    local width = math.max(text_width - indent - prefix_width - 1, 1)

    local virt_lines = {}
    for _, diagnostic in ipairs(diagnostics) do
      for i, line in ipairs(wrap(diagnostic.message, width)) do
        local lead = i == 1 and PREFIX or (" "):rep(prefix_width)
        table.insert(virt_lines, { { (" "):rep(indent) }, { lead .. line, highlights[diagnostic.severity] } })
      end
    end
    vim.api.nvim_buf_set_extmark(buf, ns, lnum, 0, { virt_lines = virt_lines })
  end
end

-- Registers the "wrapped" handler, switched on with vim.diagnostic.config({ wrapped = true }).
function M.setup()
  local function update(_, buf)
    buf = buf == 0 and vim.api.nvim_get_current_buf() or buf
    vim.schedule(function()
      render(buf)
    end)
  end
  vim.diagnostic.handlers.wrapped = { show = update, hide = update }

  local shown_wrapped = {} ---@type table<integer, boolean>
  vim.api.nvim_create_autocmd({ "OptionSet", "WinResized", "BufWinEnter" }, {
    group = vim.api.nvim_create_augroup("diagnostic_wrap", { clear = true }),
    callback = function(args)
      if args.event == "OptionSet" and args.match ~= "wrap" then
        return
      end
      vim.schedule(function()
        local seen = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local buf = vim.api.nvim_win_get_buf(win)
          if not seen[buf] then
            seen[buf] = true
            local wrapped = M.is_wrapped(buf)
            if shown_wrapped[buf] ~= wrapped then
              -- redraw all handlers, so virtual_text comes or goes too
              shown_wrapped[buf] = wrapped
              vim.diagnostic.hide(nil, buf)
              vim.diagnostic.show(nil, buf)
            else
              render(buf)
            end
          end
        end
      end)
    end,
  })
end

return M
