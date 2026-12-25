return {
  "Wansmer/treesj",
  dependencies = { "nvim-treesitter/nvim-treesitter" },
  keys = {
    {
      "<space>m",
      function()
        require("treesj").toggle()
      end,
      desc = "Toggle split/join",
    },
    {
      "<space>j",
      function()
        require("treesj").join()
      end,
      desc = "Join (fold) block",
    },
    {
      "<space>s",
      function()
        require("treesj").split()
      end,
      desc = "Split (unfold) block",
    },
  },
  opts = {
    use_default_keymaps = false,
    max_join_length = 120,
  },
}
