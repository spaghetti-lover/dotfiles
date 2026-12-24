return {
  {
    "nvim-treesitter/nvim-treesitter",
    opts = { ensure_installed = { "tlaplus" } },
  },
  {
    "mfussenegger/nvim-lint",
    opts = {
      linters_by_ft = { tla = { "sany" } },
      linters = {
        sany = function()
          return require("config.tla").linter()
        end,
      },
    },
  },
}
