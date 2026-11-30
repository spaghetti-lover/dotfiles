return {
  "spaghetti-lover/lazydebug.nvim",
  -- No releases are tagged yet, so track the default branch instead of `version = "*"`.
  event = "VeryLazy",
  opts = {},
  init = function()
    -- Pull the latest commit from GitHub in the background on every start, without opening the Lazy UI.
    -- The new code takes effect on the next Neovim start.
    vim.api.nvim_create_autocmd("User", {
      pattern = "VeryLazy",
      once = true,
      callback = function()
        vim.defer_fn(function()
          require("lazy").update({ plugins = { "lazydebug.nvim" }, show = false, wait = false })
        end, 3000)
      end,
    })
  end,
}
