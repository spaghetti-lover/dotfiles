local tla = require("config.tla")
local tlc = require("config.tlc")

vim.bo.commentstring = "\\* %s"
vim.bo.tagfunc = "v:lua.require'config.tla_tags'.tagfunc"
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
vim.keymap.set("n", "gd", "<C-]>", { buffer = true, desc = "Goto Definition" })
