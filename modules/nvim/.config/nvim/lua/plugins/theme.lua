-- One theme source per machine: Omarchy, else herdr-app (macOS only), else gruvbox.
local active = vim.fn.expand("~/.local/state/omarchy/current/theme/neovim.lua")
if vim.fn.filereadable(active) == 1 then
  return dofile(active)
end

local herdr = require("config.herdr_theme")
if vim.fn.has("mac") == 1 and vim.fn.isdirectory(herdr.home) == 1 then
  return {
    { "ellisonleao/gruvbox.nvim" },
    { "nvim-mini/mini.base16", lazy = true },
    {
      "LazyVim/LazyVim",
      opts = {
        colorscheme = function()
          if not herdr.apply() then
            vim.cmd.colorscheme("gruvbox")
          end
          herdr.watch()
        end,
      },
    },
  }
end

return {
  { "ellisonleao/gruvbox.nvim" },
  { "LazyVim/LazyVim", opts = { colorscheme = "gruvbox" } },
}
