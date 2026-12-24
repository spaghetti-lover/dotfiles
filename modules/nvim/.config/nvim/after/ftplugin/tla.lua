local tla = require("config.tla")

vim.bo.commentstring = "\\* %s"

vim.keymap.set("n", "<localleader>c", tla.check, { buffer = true, desc = "TLA+ Model Check (TLC)" })
vim.keymap.set("n", "<localleader>t", tla.translate, { buffer = true, desc = "TLA+ Translate PlusCal" })
vim.keymap.set("n", "<localleader>m", tla.edit_config, { buffer = true, desc = "TLA+ Edit Model (.cfg)" })
