local current_index = 0

local keys = {
  {
    "<leader>hh",
    function()
      require("harpoon"):list():add()
      vim.notify("Added to Harpoon", vim.log.levels.INFO)
    end,
    desc = "add file to harpoon",
  },
  {
    "<leader>hl",
    function()
      local harpoon = require("harpoon")
      harpoon.ui:toggle_quick_menu(harpoon:list())
    end,
    desc = "open harpoon menu",
  },
  {
    "<leader>hc",
    function()
      require("harpoon"):list():clear()
      current_index = 0
      vim.notify("Harpoon list cleared", vim.log.levels.INFO)
    end,
    desc = "clear harpoon list",
  },
  {
    "<leader>hn",
    function()
      local list = require("harpoon"):list()
      local length = list:length()
      if length == 0 then
        vim.notify("Harpoon list is empty", vim.log.levels.WARN)
        return
      end
      current_index = current_index % length + 1
      local item = list:get(current_index)
      if item then
        list:select(current_index)
        vim.notify("Cycling to: " .. item.value, vim.log.levels.INFO)
      end
    end,
    desc = "cycle through harpoon list",
  },
}

for i = 1, 9 do
  table.insert(keys, {
    "<leader>" .. i,
    function()
      require("harpoon"):list():select(i)
    end,
    desc = "go to file " .. i,
  })
end

return {
  "theprimeagen/harpoon",
  branch = "harpoon2",
  dependencies = { "nvim-lua/plenary.nvim" },
  keys = keys,
  config = function()
    require("harpoon"):setup({
      settings = {
        key = function()
          return "global"
        end,
      },
      default = {
        get_root_dir = function()
          return "/__harpoon_absolute__"
        end,
      },
    })
  end,
}
