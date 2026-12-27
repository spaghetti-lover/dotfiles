-- Typing in TLA+: aligned /\ and \/ lists, and tuple brackets.
local M = {}

local OPENERS = { ["("] = true, ["["] = true, ["{"] = true, ["<<"] = true }
-- Words that an expression follows, so a line can't end the item there.
local EXPECTS_MORE = {
  IF = true,
  THEN = true,
  ELSE = true,
  LET = true,
  IN = true,
  CASE = true,
  OTHER = true,
  CHOOSE = true,
  DOMAIN = true,
  ENABLED = true,
  EXCEPT = true,
  LAMBDA = true,
  SUBSET = true,
  UNCHANGED = true,
  UNION = true,
}

---@return {text: string, col: integer, kind: "word"|"open"|"close"|"operator"|"value"}[]
local function tokens(line)
  local found, at = {}, 1
  while true do
    at = line:find("%S", at)
    if not at or line:find("^\\%*", at) or line:find("^%(%*", at) then
      return found
    end
    local text, kind
    for _, try in ipairs({
      { "^[%w_]+", "word" },
      { '^"[^"]*"?', "value" },
      { "^<<", "open" },
      { "^>>", "close" },
      { "^[%(%[{]", "open" },
      { "^[%)%]}]", "close" },
      { "^['@]", "value" },
      { "^/\\", "operator" },
      { "^\\/", "operator" },
      { "^\\%a+", "operator" },
      { "^,", "operator" },
      { "^[^%w%s_%(%)%[%]{}\"',\\]+", "operator" },
      { "^.", "operator" },
    }) do
      text = line:match(try[1], at)
      if text then
        kind = try[2]
        break
      end
    end
    table.insert(found, { text = text, col = at - 1, kind = kind })
    at = at + #text
  end
end

local function operand(token)
  if not token then
    return false
  end
  return token.kind == "close" or token.kind == "value" or (token.kind == "word" and not EXPECTS_MORE[token.text])
end

-- The list bullets on a line that are still open at its end, as opposed to /\ between two operands.
---@return {text: string, col: integer, content: integer}[]
local function bullets(list)
  local open, depth = {}, 0
  for i, token in ipairs(list) do
    if token.kind == "open" then
      depth = depth + 1
    elseif token.kind == "close" then
      depth = depth - 1
      while #open > 0 and open[#open].depth > depth do
        table.remove(open)
      end
    elseif (token.text == "/\\" or token.text == "\\/") and not operand(list[i - 1]) then
      local next_token = list[i + 1]
      table.insert(open, {
        text = token.text,
        col = token.col,
        content = next_token and next_token.col or token.col + 3,
        depth = depth,
      })
    end
  end
  return open
end

-- Whether an expression has to go on.
local function unfinished(list)
  local last = list[#list]
  if not last then
    return false
  end
  if not operand(last) then
    return true
  end
  local depth, need = 0, { IF = 0, LET = 0 }
  for _, token in ipairs(list) do
    if token.kind == "open" then
      depth = depth + 1
    elseif token.kind == "close" then
      depth = depth - 1
    elseif token.text == "IF" or token.text == "LET" then
      need[token.text] = need[token.text] + 1
    elseif token.text == "ELSE" then
      need.IF = need.IF - 1
    elseif token.text == "IN" then
      need.LET = need.LET - 1
    end
  end
  return depth > 0 or need.IF > 0 or need.LET > 0
end

-- The innermost list item that the end of `line` belongs to, and everything written in it.
local function enclosing(row, line, limit)
  local below = tokens(line)
  local indent = limit or math.huge
  while true do
    local open = bullets(tokens(line))
    for i = #open, 1, -1 do
      if open[i].col < indent then
        local item = {}
        for _, token in ipairs(below) do
          table.insert(item, token)
        end
        return open[i], item, row
      end
    end
    indent = math.min(indent, #line:match("^%s*"))
    row = row - 1
    line = row > 0 and vim.fn.getline(row) or ""
    if indent == 0 or not line:find("%S") then
      return
    end
    local above = tokens(line)
    vim.list_extend(above, below)
    below = above
  end
end

-- The text a line after `line` starts with, or nil to leave it to nvim.
local function next_prefix(row, line)
  if line:match("^%s*\\%*") or line:match("^%s*%(%*") or line:match("^%s*[-=][-=][-=][-=]") then
    return
  end
  local list = tokens(line)
  if #list == 0 then
    return
  end
  local bullet, item, from = enclosing(row, line)
  if bullet then
    -- Only the item itself decides whether it is finished, not what comes before it.
    while #item > 0 and not (item[1].text == bullet.text and item[1].col == bullet.col) do
      table.remove(item, 1)
    end
    if not unfinished(item) then
      return (" "):rep(bullet.col) .. bullet.text .. " "
    end
    return (" "):rep(from == row and bullet.content or #line:match("^%s*"))
  end
  if list[#list].text == "==" then
    return (" "):rep(#line:match("^%s*") + vim.fn.shiftwidth())
  end
end

local function replace_indent(prefix)
  -- 0<C-d> drops the indent nvim adds.
  return "0<C-d>" .. prefix:gsub("<", "<lt>"):gsub("\\", "<Bslash>")
end

-- Enter on an empty item steps out to the list around it, or ends the list.
function M.step_out()
  local row = vim.fn.line(".")
  local line = vim.api.nvim_get_current_line()
  local open = bullets(tokens(line))
  local prefix = ""
  if #open > 0 then
    local outer = #open > 1 and open[#open - 1]
    if not outer and row > 1 and vim.fn.getline(row - 1):find("%S") then
      outer = enclosing(row - 1, vim.fn.getline(row - 1), open[1].col)
    end
    prefix = outer and (" "):rep(outer.col) .. outer.text .. " " or ""
  end
  vim.api.nvim_set_current_line(prefix)
  vim.api.nvim_win_set_cursor(0, { row, #prefix })
end

local function default_enter()
  -- mini.pairs opens up brackets around the cursor.
  return _G.MiniPairs and MiniPairs.cr() or vim.keycode("<cr>")
end

local function enter()
  local line, col = vim.api.nvim_get_current_line(), vim.api.nvim_win_get_cursor(0)[2]
  local before, after = line:sub(1, col), line:sub(col + 1)
  if after:find("%S") or not before:find("%S") then
    local prefix = after:match("^%s*[/\\][/\\]") and next_prefix(vim.fn.line("."), before)
    -- Splitting a line before a bullet: align that bullet, don't add one.
    if prefix then
      local column = prefix:match("^%s*")
      return vim.keycode("<cr>" .. replace_indent(column) .. ("<Del>"):rep(#after:match("^%s*")))
    end
    return default_enter()
  end
  local bare = vim.trim(before):gsub("[/\\][/\\]", "")
  if (bare == "" or not bare:find("%S")) or before:match("^%s*\\%*%s*$") then
    return vim.keycode("<Cmd>lua require('config.tla_edit').step_out()<CR>")
  end
  local prefix = next_prefix(vim.fn.line("."), before)
  return prefix and vim.keycode("<cr>" .. replace_indent(prefix)) or default_enter()
end

local function open_below()
  local row = vim.fn.line(".")
  local prefix = vim.v.count == 0 and next_prefix(row, vim.api.nvim_get_current_line())
  return prefix and vim.keycode("o" .. replace_indent(prefix)) or "o"
end

local function around()
  local line, col = vim.api.nvim_get_current_line(), vim.api.nvim_win_get_cursor(0)[2]
  return line:sub(1, col), line:sub(col + 1)
end

local function less()
  local before, after = around()
  local run = before:match("<*$")
  -- The second < of a pair, unless a name follows it.
  if #run % 2 == 1 and not after:match('^[%w_"]') and not before:find("\\*", 1, true) then
    return vim.keycode("<lt>>><C-g>U<Left><C-g>U<Left>")
  end
  return "<"
end

local function greater()
  local before, after = around()
  if after:match("^>>") or (after:match("^>") and before:match(">$")) then
    return vim.keycode("<C-g>U<Right>")
  end
  return ">"
end

local function backspace()
  local before, after = around()
  if before:match("<<$") and after:match("^>>") then
    return vim.keycode("<BS><BS><Del><Del>")
  end
  return _G.MiniPairs and MiniPairs.bs() or vim.keycode("<BS>")
end

local function map(mode, lhs, fn, desc, buf)
  vim.keymap.set(mode, lhs, fn, { buffer = buf, expr = true, replace_keycodes = false, desc = desc })
end

-- Comments work the same in a spec and its model.
function M.comments(buf)
  vim.bo[buf].commentstring = "\\* %s"
  vim.bo[buf].comments = "s:(*,mb:*,ex:*),b:\\*"
end

function M.setup(buf)
  M.comments(buf)
  -- blink.cmp keeps the mappings it finds as fallbacks, so its own have to go first when the file is reloaded.
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
    if vim.startswith(mapping.desc or "", "blink.cmp: ") then
      vim.keymap.del("i", mapping.lhs, { buffer = buf })
    end
  end
  vim.keymap.set("i", "'", "'", { buffer = buf, desc = "Prime" })
  map("i", "<CR>", enter, "TLA+ New Line", buf)
  map("n", "o", open_below, "TLA+ Open Line Below", buf)
  map("i", "<", less, "TLA+ Open Tuple", buf)
  map("i", ">", greater, "TLA+ Close Tuple", buf)
  map("i", "<BS>", backspace, "TLA+ Backspace", buf)
end

return M
