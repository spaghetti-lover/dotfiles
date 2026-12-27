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
  {
    "stevearc/conform.nvim",
    opts = {
      formatters_by_ft = { tla = { "tlafmt" } },
      formatters = {
        tlafmt = {
          format = function(...)
            return require("config.tla_format").format(...)
          end,
          condition = function()
            return require("config.tla_format").available()
          end,
        },
      },
    },
  },
  {
    "saghen/blink.cmp",
    opts = {
      sources = {
        -- Without paths, which the / of /\ would list.
        per_filetype = {
          tla = { "lsp", "snippets", "buffer" },
          tlacfg = { "lsp", "buffer" },
        },
        providers = {
          snippets = {
            -- Not in names that continue: L!Op, r.field, \in.
            should_show_items = function(ctx)
              return vim.bo.filetype ~= "tla" or not ctx.line:sub(1, ctx.cursor[2]):find("[!.\\][%w_]*$")
            end,
          },
        },
      },
      completion = {
        list = {
          selection = {
            -- In TLA+, Enter starts the next /\ line unless an item was picked; <C-y> takes the first one.
            preselect = function()
              return not vim.list_contains({ "tla", "tlacfg" }, vim.bo.filetype)
            end,
          },
        },
      },
    },
  },
}
