local state_file = vim.fn.stdpath("state") .. "/cmp_autocomplete"

local function load_auto()
  local f = io.open(state_file, "r")
  if not f then
    return true -- default: auto-complete on
  end
  local v = f:read("*l")
  f:close()
  return v ~= "off"
end

local function save_auto(on)
  local f = io.open(state_file, "w")
  if f then
    f:write(on and "on" or "off")
    f:close()
  end
end

return {
  "hrsh7th/nvim-cmp",
  event = { "InsertEnter", "CmdlineEnter" },

  keys = {
    {
      "<leader>ta",
      function()
        local cmp = require("cmp")
        local on = not load_auto()
        save_auto(on)
        cmp.setup({
          completion = { autocomplete = on and { cmp.TriggerEvent.TextChanged } or false },
        })
        vim.notify("Auto-complete " .. (on and "enabled" or "disabled"), vim.log.levels.INFO, { title = "cmp" })
      end,
      desc = "Toggle cmp auto-complete",
    },
  },

  dependencies = {
    {
      "L3MON4D3/LuaSnip",
      build = (function()
        if vim.fn.has("win32") == 1 or vim.fn.executable("make") == 0 then
          return
        end
        return "make install_jsregexp"
      end)(),
      dependencies = { "rafamadriz/friendly-snippets" },
    },
    "saadparwaiz1/cmp_luasnip",
    "hrsh7th/cmp-nvim-lsp",
    "hrsh7th/cmp-nvim-lsp-signature-help",
    "hrsh7th/cmp-buffer",
    "hrsh7th/cmp-path",
    "hrsh7th/cmp-cmdline",
    "hrsh7th/cmp-nvim-lua",
  },

  config = function()
    local cmp = require("cmp")
    local luasnip = require("luasnip")
    local compare = require("cmp.config.compare")

    -- Highlights follow the active colorscheme, so every Themery theme works
    local function define_cmp_hls()
      local links = {
        CmpNormal = "NormalFloat",
        CmpBorder = "FloatBorder",
        CmpSel = "PmenuSel",
        CmpGhostText = "Comment",
        CmpItemAbbrMatch = "Special",
        CmpItemAbbrMatchFuzzy = "Special",
        CmpItemAbbrDeprecated = "Comment",
        CmpItemMenu = "Comment",
      }

      local kind_links = {
        Function = { "Function", "Method", "Constructor" },
        Identifier = { "Variable", "Field", "Property", "Reference" },
        Type = { "Class", "Interface", "Struct", "Module", "Enum", "TypeParameter" },
        Keyword = { "Keyword", "Operator" },
        String = { "Snippet", "Text", "Value" },
        Constant = { "Constant", "EnumMember", "Unit", "Event", "Color" },
        Directory = { "File", "Folder" },
      }

      for target, kinds in pairs(kind_links) do
        for _, kind in ipairs(kinds) do
          links["CmpItemKind" .. kind] = target
        end
      end

      for group, target in pairs(links) do
        vim.api.nvim_set_hl(0, group, { link = target })
      end
    end

    define_cmp_hls()

    vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("CmpHighlights", { clear = true }),
      callback = define_cmp_hls,
    })

    -- Snippets
    luasnip.config.setup({
      history = true,
      updateevents = "TextChanged,TextChangedI",
      enable_autosnippets = true,
    })
    require("luasnip.loaders.from_vscode").lazy_load()

    -- Icons (Nerd Font codicons, written as escapes so copy/paste can't drop them)
    local kind_icons = {
      Text = "\u{ea93}",
      Method = "\u{ea8c}",
      Function = "\u{ea8c}",
      Constructor = "\u{ea8c}",
      Field = "\u{eb5f}",
      Variable = "\u{ea88}",
      Class = "\u{eb5b}",
      Interface = "\u{eb61}",
      Module = "\u{ea8b}",
      Property = "\u{eb65}",
      Unit = "\u{ea96}",
      Value = "\u{ea95}",
      Enum = "\u{ea95}",
      Keyword = "\u{eb62}",
      Snippet = "\u{eb66}",
      Color = "\u{eb5c}",
      File = "\u{ea7b}",
      Reference = "\u{ea94}",
      Folder = "\u{ea83}",
      EnumMember = "\u{eb5e}",
      Constant = "\u{eb5d}",
      Struct = "\u{ea91}",
      Event = "\u{ea86}",
      Operator = "\u{eb64}",
      TypeParameter = "\u{ea92}",
    }

    local source_labels = {
      nvim_lsp = "LSP",
      nvim_lsp_signature_help = "Sig",
      luasnip = "Snip",
      buffer = "Buf",
      path = "Path",
      cmdline = "Cmd",
      nvim_lua = "Lua",
    }

    -- Helpers
    local function has_words_before()
      local line, col = unpack(vim.api.nvim_win_get_cursor(0))
      return col ~= 0 and vim.api.nvim_buf_get_lines(0, line - 1, line, true)[1]:sub(col, col):match("%s") == nil
    end

    local function truncate(text, max)
      if text and vim.fn.strchars(text) > max then
        return vim.fn.strcharpart(text, 0, max - 1) .. "…"
      end
      return text
    end

    -- Insert-mode completion
    cmp.setup({

      performance = {
        debounce = 60,
        throttle = 30,
        max_view_entries = 20,
      },

      snippet = {
        expand = function(args)
          luasnip.lsp_expand(args.body)
        end,
      },

      experimental = {
        ghost_text = { hl_group = "CmpGhostText" },
      },

      window = {
        completion = cmp.config.window.bordered({
          border = "rounded",
          winhighlight = "Normal:CmpNormal,FloatBorder:CmpBorder,CursorLine:CmpSel,Search:None",
          col_offset = -3,
          side_padding = 0,
          scrollbar = false,
        }),
        documentation = cmp.config.window.bordered({
          border = "rounded",
          winhighlight = "Normal:CmpNormal,FloatBorder:CmpBorder,Search:None",
          max_width = 80,
          max_height = 20,
          scrollbar = false,
        }),
      },

      mapping = cmp.mapping.preset.insert({

        ["<C-j>"] = cmp.mapping.select_next_item({ behavior = cmp.SelectBehavior.Select }),
        ["<C-k>"] = cmp.mapping.select_prev_item({ behavior = cmp.SelectBehavior.Select }),

        ["<C-d>"] = cmp.mapping.scroll_docs(4),
        ["<C-u>"] = cmp.mapping.scroll_docs(-4),

        ["<C-Space>"] = cmp.mapping.complete(),
        ["<C-e>"] = cmp.mapping.abort(),

        ["<C-y>"] = cmp.mapping.confirm({ select = true }),

        ["<C-l>"] = cmp.mapping(function()
          if luasnip.expand_or_locally_jumpable() then
            luasnip.expand_or_jump()
          end
        end, { "i", "s" }),

        ["<C-h>"] = cmp.mapping(function()
          if luasnip.locally_jumpable(-1) then
            luasnip.jump(-1)
          end
        end, { "i", "s" }),

        ["<Tab>"] = cmp.mapping(function(fallback)
          if cmp.visible() then
            cmp.confirm({ select = true })
          elseif luasnip.expand_or_locally_jumpable() then
            luasnip.expand_or_jump()
          elseif has_words_before() then
            cmp.complete()
          else
            fallback()
          end
        end, { "i", "s" }),

        ["<S-Tab>"] = cmp.mapping(function(fallback)
          if cmp.visible() then
            cmp.select_prev_item()
          elseif luasnip.locally_jumpable(-1) then
            luasnip.jump(-1)
          else
            fallback()
          end
        end, { "i", "s" }),
      }),

      sources = cmp.config.sources({
        { name = "nvim_lsp", priority = 1000 },
        { name = "nvim_lsp_signature_help", priority = 900 },
        { name = "luasnip", priority = 800 },
        { name = "path", priority = 300 },
      }, {
        {
          name = "buffer",
          priority = 500,
          option = {
            get_bufnrs = function()
              return vim.tbl_filter(function(b)
                return vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == ""
              end, vim.api.nvim_list_bufs())
            end,
          },
        },
      }),

      -- Layout: [icon]  name  Kind · Source
      formatting = {
        fields = { "kind", "abbr", "menu" },
        expandable_indicator = true,
        format = function(entry, item)
          local kind = item.kind
          local source = source_labels[entry.source.name] or entry.source.name
          item.kind = " " .. (kind_icons[kind] or " ") .. " "
          item.abbr = truncate(item.abbr, 40)
          item.menu = string.format("  %s · %s", kind, source)
          return item
        end,
      },

      completion = {
        completeopt = "menu,menuone,noinsert",
        autocomplete = load_auto() and { cmp.TriggerEvent.TextChanged } or false,
      },

      sorting = {
        priority_weight = 2,
        comparators = {
          compare.offset,
          compare.exact,
          compare.score,
          compare.recently_used,
          compare.locality,
          compare.kind,
          compare.length,
          compare.order,
        },
      },

      enabled = function()
        local ctx = require("cmp.config.context")
        if vim.api.nvim_get_mode().mode == "c" then
          return true
        end
        return not ctx.in_treesitter_capture("comment") and not ctx.in_syntax_group("Comment")
      end,
    })

    cmp.setup.filetype("lua", {
      sources = cmp.config.sources({
        { name = "nvim_lua" },
        { name = "nvim_lsp", priority = 1000 },
        { name = "luasnip", priority = 800 },
        { name = "path", priority = 300 },
      }, {
        { name = "buffer" },
      }),
    })

    cmp.setup.cmdline({ "/", "?" }, {
      mapping = cmp.mapping.preset.cmdline(),
      sources = { { name = "buffer" } },
    })

    cmp.setup.cmdline(":", {
      mapping = cmp.mapping.preset.cmdline({
        ["<Tab>"] = {
          c = function()
            if cmp.visible() then
              cmp.confirm({ select = true })
            else
              cmp.complete()
            end
          end,
        },
      }),
      sources = cmp.config.sources(
        { { name = "path" } },
        { { name = "cmdline", option = { ignore_cmds = { "Man", "!" } } } }
      ),
      matching = { disallow_symbol_nonprefix_matching = false },
    })
  end,
}
