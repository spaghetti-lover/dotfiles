-- TLA+ operators: how they are typed, their math symbol, and what they mean.
-- Used by completion, hover, and the symbol display.
local M = {}

---@class tla.Symbol
---@field text string
---@field glyph? string
---@field doc string

---@type tla.Symbol[]
M.operators = {}
for _, item in ipairs({
  { "/\\", "∧", "and" },
  { "\\/", "∨", "or" },
  { "~", "¬", "not" },
  { "=>", "⇒", "implies" },
  { "<=>", "≡", "if and only if" },
  { "==", "≜", "is defined as" },
  { "/=", "≠", "not equal" },
  { "#", "≠", "not equal" },
  { "<=", "≤", "less than or equal" },
  { "=<", "≤", "less than or equal" },
  { ">=", "≥", "greater than or equal" },
  { "<<", "⟨", "start of a tuple or sequence" },
  { ">>", "⟩", "end of a tuple or sequence" },
  { "|->", "↦", "maps to, in functions and records" },
  { "->", "→", "set of functions, or a CASE arm" },
  { "<-", "←", "is replaced by, in INSTANCE and models" },
  { "[]", "□", "always; also separates CASE arms" },
  { "<>", "◇", "eventually" },
  { "~>", "⤳", "leads to" },
  { "\\in", "∈", "is an element of" },
  { "\\notin", "∉", "is not an element of" },
  { "\\subseteq", "⊆", "is a subset of or equal to" },
  { "\\subset", "⊂", "proper subset (not defined by the standard modules)" },
  { "\\supseteq", "⊇", "superset or equal (not defined by the standard modules)" },
  { "\\cup", "∪", "set union" },
  { "\\union", "∪", "set union" },
  { "\\cap", "∩", "set intersection" },
  { "\\intersect", "∩", "set intersection" },
  { "\\", nil, "set difference" },
  { "\\X", "×", "Cartesian product" },
  { "\\times", "×", "Cartesian product" },
  { "\\A", "∀", "for all" },
  { "\\E", "∃", "there exists" },
  { "\\AA", nil, "temporal for all" },
  { "\\EE", nil, "temporal there exists" },
  { "\\land", "∧", "and" },
  { "\\lor", "∨", "or" },
  { "\\lnot", "¬", "not" },
  { "\\neg", "¬", "not" },
  { "\\equiv", "≡", "if and only if" },
  { "\\leq", "≤", "less than or equal" },
  { "\\geq", "≥", "greater than or equal" },
  { "\\div", "÷", "integer division" },
  { "\\o", "∘", "sequence concatenation (Sequences)" },
  { "\\circ", "∘", "sequence concatenation (Sequences)" },
  { "\\oplus", "⊕", "user-definable; adds bags in Bags" },
  { "\\ominus", "⊖", "user-definable; subtracts bags in Bags" },
  { "\\otimes", "⊗", "user-definable operator" },
  { "\\prec", "≺", "user-definable order" },
  { "\\preceq", "⪯", "user-definable order" },
  { "\\succ", "≻", "user-definable order" },
  { "\\succeq", "⪰", "user-definable order" },
  { "\\sqsubseteq", "⊑", "user-definable; sub-bag in Bags" },
  { "\\sim", "∼", "user-definable relation" },
  { "\\approx", "≈", "user-definable relation" },
  { "..", nil, "integer range: 1..3 is {1, 2, 3}" },
  { ":>", nil, "one-point function: d :> e (TLC)" },
  { "@@", nil, "merge two functions, the left one wins (TLC)" },
  { "'", nil, "prime: the value in the next state" },
  { "%", nil, "modulus" },
}) do
  table.insert(M.operators, { text = item[1], glyph = item[2], doc = item[3] })
end

M.keywords = {
  ASSUME = "States a fact about the constants; TLC checks it before the run.",
  BOOLEAN = "The set {TRUE, FALSE}.",
  CASE = "CASE p1 -> e1 [] p2 -> e2 [] OTHER -> e: the value of an arm whose test is true.",
  CHOOSE = "CHOOSE x \\in S : P(x): some fixed element that satisfies P. Always the same one, not a random one.",
  CONSTANT = "Declares a value that the model (.cfg) supplies.",
  CONSTANTS = "Declares values that the model (.cfg) supplies.",
  DOMAIN = "DOMAIN f: the set of arguments of the function f.",
  ELSE = "The other branch of IF.",
  ENABLED = "ENABLED A: whether the action A is possible in this state.",
  EXCEPT = "[f EXCEPT ![x] = e]: f, changed at x only. @ is the old value.",
  EXTENDS = "Adds the definitions and declarations of other modules.",
  FALSE = "The false value.",
  IF = "IF p THEN a ELSE b. The ELSE is required.",
  IN = "Starts the expression that uses the LET definitions.",
  INSTANCE = "Adds another module's definitions, with its constants and variables substituted.",
  LAMBDA = "LAMBDA x : e: an operator without a name, only as an operator's argument.",
  LET = "LET d == e IN f: definitions local to f.",
  LOCAL = "Keeps a definition out of modules that extend this one.",
  OTHER = "The CASE arm used when no other test is true.",
  RECURSIVE = "RECURSIVE Op(_): declares an operator before its recursive definition.",
  SF_vars = "SF_vars(A): strong fairness, A happens if it is enabled again and again.",
  STRING = "The set of all strings.",
  SUBSET = "SUBSET S: the set of all subsets of S.",
  THEN = "The first branch of IF.",
  THEOREM = "States a theorem.",
  TRUE = "The true value.",
  UNCHANGED = "UNCHANGED v: v' = v. Takes one variable or a tuple.",
  UNION = "UNION S: the union of the sets in S.",
  VARIABLE = "Declares state that changes between steps.",
  VARIABLES = "Declares state that changes between steps.",
  WF_vars = "WF_vars(A): weak fairness, A happens if it stays enabled.",
}

M.model_keywords = {
  SPECIFICATION = "The temporal formula to check, instead of INIT and NEXT.",
  INIT = "The initial-state predicate.",
  NEXT = "The next-state action.",
  CONSTANT = "Gives a constant its value: N = 3, or N <- Definition.",
  CONSTANTS = "Gives constants their values, one per line.",
  INVARIANT = "Must hold in every reachable state.",
  INVARIANTS = "Must hold in every reachable state.",
  PROPERTY = "A temporal formula every behavior must satisfy.",
  PROPERTIES = "Temporal formulas every behavior must satisfy.",
  CONSTRAINT = "TLC does not look beyond states where this is false.",
  ACTION_CONSTRAINT = "TLC ignores steps where this is false.",
  SYMMETRY = "A set of permutations that lets TLC skip equivalent states.",
  VIEW = "The expression that tells states apart.",
  CHECK_DEADLOCK = "TRUE or FALSE: whether a state without a next state is an error.",
  POSTCONDITION = "Evaluated once after the run.",
  ALIAS = "Replaces the variables shown in error traces.",
}

local by_text = {}
for _, operator in ipairs(M.operators) do
  by_text[operator.text] = operator
end

-- The operator under a 0-based byte column, preferring the longest.
---@return tla.Symbol?
function M.at(line, col)
  local word_from = line:sub(1, col + 1):match("()\\%a*$")
  if word_from then
    local word = line:sub(word_from):match("^\\%a+")
    if word then
      return by_text[word]
    end
  end
  for size = 3, 1, -1 do
    for from = math.max(col + 2 - size, 1), col + 1 do
      local found = by_text[line:sub(from, from + size - 1)]
      if found then
        return found
      end
    end
  end
end

-- Display: window matches that conceal the ASCII form. The cursor line keeps showing the real text.

local patterns
local function conceal_patterns()
  if patterns then
    return patterns
  end
  patterns = {}
  -- Symbols that are part of a longer one, or of a `====` line.
  local special = {
    ["=="] = [[=\@<!==[=>]\@!]],
    ["=>"] = [[[<=]\@<!=>]],
    ["<="] = [[<\@<!<==\@![>]\@!]],
    ["=<"] = [[=\@<!=<<\@!]],
    [">="] = [[>\@<!>==\@!]],
    ["->"] = [[[-|]\@<!->]],
    ["<-"] = [[<\@<!<--\@!]],
    ["<>"] = [[<\@<!<>>\@!]],
    ["<<"] = "<<",
    [">>"] = ">>",
    ["~"] = [[\~>\@!]],
    ["/="] = [[/==\@!]],
  }
  for _, operator in ipairs(M.operators) do
    if operator.glyph then
      local pattern = special[operator.text] or [[\V]] .. operator.text:gsub("\\", "\\\\")
      if operator.text:match("^\\%a+$") then
        pattern = pattern .. [[\m\a\@!]]
      end
      table.insert(patterns, { [[\C]] .. pattern, operator.glyph })
    end
  end
  return patterns
end

local shown = false

local function refresh(win)
  for _, id in ipairs(vim.w[win].tla_symbols or {}) do
    pcall(vim.fn.matchdelete, id, win)
  end
  vim.w[win].tla_symbols = nil
  if vim.bo[vim.api.nvim_win_get_buf(win)].filetype ~= "tla" then
    return
  end
  if shown then
    local ids = {}
    for _, item in ipairs(conceal_patterns()) do
      table.insert(ids, vim.fn.matchadd("Conceal", item[1], 10, -1, { window = win, conceal = item[2] }))
    end
    vim.w[win].tla_symbols = ids
  end
  vim.wo[win][0].conceallevel = shown and 2 or 0
  vim.wo[win][0].concealcursor = ""
end

function M.toggle()
  shown = not shown
  local group = vim.api.nvim_create_augroup("tla_symbols", { clear = true })
  if shown then
    vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew", "FileType" }, {
      group = group,
      callback = function()
        refresh(vim.api.nvim_get_current_win())
      end,
    })
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    refresh(win)
  end
  vim.notify(shown and "Math symbols on" or "Math symbols off", vim.log.levels.INFO, { title = "TLA+" })
end

return M
