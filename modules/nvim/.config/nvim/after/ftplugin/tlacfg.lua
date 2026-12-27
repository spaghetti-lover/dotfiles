local buf = vim.api.nvim_get_current_buf()

require("config.tla_edit").comments(buf)
require("config.tla_lsp").start(buf)
require("config.tla").model_keys(buf)
