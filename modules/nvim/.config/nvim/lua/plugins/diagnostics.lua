return {
  {
    "neovim/nvim-lspconfig",
    opts = {
      diagnostics = {
        -- with 'wrap', config.diagnostic_wrap shows the full messages below the line instead
        virtual_text = function(_, buf)
          if require("config.diagnostic_wrap").is_wrapped(buf) then
            return false
          end
          return { spacing = 4, source = "if_many", prefix = "●" }
        end,
        wrapped = true,
      },
    },
    init = function()
      require("config.diagnostic_wrap").setup()
    end,
  },
}
