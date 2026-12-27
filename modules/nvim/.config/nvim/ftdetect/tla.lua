-- A .cfg next to a spec of the same name is its TLC model; other .cfg files keep their filetype.
vim.filetype.add({
  pattern = {
    [".*%.cfg"] = {
      function(path)
        if vim.uv.fs_stat((path:gsub("%.cfg$", ".tla"))) then
          return "tlacfg"
        end
      end,
      { priority = 10 },
    },
  },
})
