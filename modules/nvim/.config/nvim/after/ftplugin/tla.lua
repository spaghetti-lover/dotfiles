local tla = require("config.tla")
local tlc = require("config.tlc")

local buf = vim.api.nvim_get_current_buf()

vim.bo.shiftwidth = 4 -- like tlafmt
-- Format on save here, though not elsewhere; <leader>uF still turns it off.
if vim.b.autoformat == nil then
  vim.b.autoformat = true
end

require("config.tla_edit").setup(buf)
require("config.tla_lsp").start(buf)
tla.lint_on_change(buf)
tla.new_spec()

vim.keymap.set("n", "<localleader>c", tla.check, { buffer = true, desc = "TLA+ Model Check (TLC)" })
vim.keymap.set("n", "<localleader>t", tla.translate, { buffer = true, desc = "TLA+ Translate PlusCal" })
vim.keymap.set("n", "<localleader>m", tla.toggle_config, { buffer = true, desc = "TLA+ Toggle Model (.cfg)" })
vim.keymap.set("n", "<localleader>o", tlc.toggle, { buffer = true, desc = "TLA+ Toggle TLC Result" })
vim.keymap.set("n", "<localleader>x", tlc.stop, { buffer = true, desc = "TLA+ Stop TLC" })
vim.keymap.set("n", "<localleader>d", tla.toggle_deadlock, { buffer = true, desc = "TLA+ Toggle Deadlock Check" })
vim.keymap.set("n", "<localleader>i", tla.invariants, { buffer = true, desc = "TLA+ Invariants and Properties" })
vim.keymap.set("n", "<localleader>e", tla.evaluate, { buffer = true, desc = "TLA+ Evaluate Expression" })
vim.keymap.set("x", "<localleader>e", tla.evaluate_selection, { buffer = true, desc = "TLA+ Evaluate Selection" })
vim.keymap.set("n", "<localleader>p", tla.pdf, { buffer = true, desc = "TLA+ Open as PDF" })
vim.keymap.set("n", "<localleader>u", function()
  require("config.tla_symbols").toggle()
end, { buffer = true, desc = "TLA+ Toggle Math Symbols" })
