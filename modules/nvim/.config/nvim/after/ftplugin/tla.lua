local tla = require("config.tla")
local tlc = require("config.tlc")

vim.bo.commentstring = "\\* %s"
tla.new_spec()

vim.keymap.set("n", "<localleader>c", tla.check, { buffer = true, desc = "TLA+ Model Check (TLC)" })
vim.keymap.set("n", "<localleader>t", tla.translate, { buffer = true, desc = "TLA+ Translate PlusCal" })
vim.keymap.set("n", "<localleader>m", tla.toggle_config, { buffer = true, desc = "TLA+ Toggle Model (.cfg)" })
vim.keymap.set("n", "<localleader>o", tlc.toggle, { buffer = true, desc = "TLA+ Toggle TLC Result" })
vim.keymap.set("n", "<localleader>x", tlc.stop, { buffer = true, desc = "TLA+ Stop TLC" })
vim.keymap.set("n", "<localleader>d", tla.toggle_deadlock, { buffer = true, desc = "TLA+ Toggle Deadlock Check" })
