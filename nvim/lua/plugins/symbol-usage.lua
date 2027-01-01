return {
  "Wansmer/symbol-usage.nvim",
  event = "LspAttach",

  config = function()
    local SymbolKind = vim.lsp.protocol.SymbolKind

    local function text_format(symbol)
      local parts = {}

      if symbol.references then
        local count = symbol.references
        local word = count <= 1 and "usage" or "usages"
        table.insert(parts, string.format("%s %s", count == 0 and "no" or count, word))
      end

      if symbol.implementation and symbol.implementation > 0 then
        local word = symbol.implementation == 1 and "impl" or "impls"
        table.insert(parts, string.format("%d %s", symbol.implementation, word))
      end

      return table.concat(parts, ", ")
    end

    require("symbol-usage").setup({
      vt_position = "end_of_line",
      hl = { link = "Comment" },
      kinds = {
        SymbolKind.Function,
        SymbolKind.Method,
        SymbolKind.Interface,
        SymbolKind.Struct,
        SymbolKind.Class,
        SymbolKind.Constant,
      },
      references = { enabled = true, include_declaration = false },
      definition = { enabled = false },
      implementation = { enabled = true },
      text_format = text_format,
    })
  end,
}
