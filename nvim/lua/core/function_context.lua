local M = {}
local ns = vim.api.nvim_create_namespace("function_context_hint")

local FT_LABELS = {
  python = "def",
  go = "func",
  rust = "fn",
  lua = "function",
  javascript = "function",
  typescript = "function",
  cpp = "void",
  c = "void",
  java = "method",
  ruby = "def",
  php = "function",
  swift = "func",
  kotlin = "fun",
  scala = "def",
  haskell = "let",
  elixir = "def",
  erlang = "fun",
  zig = "fn",
  nim = "proc",
  crystal = "def",
  ocaml = "let",
  fsharp = "let",
  dart = "void",
  r = "function",
  julia = "function",
}

local METHOD_LABELS = {
  python = "def",
  java = "method",
  ruby = "def",
  javascript = "method",
  typescript = "method",
  go = "func",
  rust = "fn",
  cpp = "method",
  kotlin = "fun",
  swift = "func",
}

-- key: winid, value: { row, text }
local last_render = {}

local timer = vim.uv.new_timer()
local DEBOUNCE_MS = 80

local function is_function_node(node)
  local t = node:type()
  return t:find("function", 1, true) or t:find("method", 1, true) or t == "constructor_declaration"
end

local function find_identifier(root, bufnr)
  local queue = { root }
  local i = 1
  while i <= #queue do
    local node = queue[i]
    i = i + 1
    local t = node:type()
    if t == "identifier" or t == "property_identifier" or t == "field_identifier" then
      return vim.treesitter.get_node_text(node, bufnr)
    end
    for child in node:iter_children() do
      queue[#queue + 1] = child
    end
  end
end

local function name_from_related_node(node, bufnr)
  if not node then
    return nil
  end
  for _, field in ipairs({ "name", "declarator" }) do
    local nodes = node:field(field)
    if nodes and nodes[1] then
      local name = find_identifier(nodes[1], bufnr)
      if name then
        return name
      end
    end
  end
  local start_row = node:range()
  local line = vim.api.nvim_buf_get_lines(bufnr, start_row, start_row + 1, false)[1] or ""
  return line:match("function%s+([%w_%.:]+)")
    or line:match("def%s+([%w_]+)")
    or line:match("func%s+[%w_()%s%*]*%s([%w_]+)%s*%(")
    or line:match("([%w_]+)%s*[:=]%s*function")
    or line:match("([%w_]+)%s*=%s*.-=>")
end

local function name_from_node(node, bufnr)
  return name_from_related_node(node, bufnr) or name_from_related_node(node:parent(), bufnr) or "<anonymous>"
end

local function get_label(ft, node)
  local t = node:type()
  if t == "constructor_declaration" then
    return "new"
  end
  if t:find("arrow", 1, true) then
    return "=>"
  end
  if t == "lambda_expression" or t == "lambda" then
    return "lambda"
  end
  if t:find("method", 1, true) then
    return METHOD_LABELS[ft] or "method"
  end
  return FT_LABELS[ft] or "function"
end

local function current_function_stack(bufnr, row, col)
  local ok, node = pcall(vim.treesitter.get_node, {
    bufnr = bufnr,
    pos = { row, col },
    ignore_injections = false,
  })
  if not ok or not node then
    return nil
  end

  local ft = vim.bo[bufnr].filetype
  local results = {}
  while node do
    if is_function_node(node) then
      table.insert(results, 1, {
        label = get_label(ft, node),
        name = name_from_node(node, bufnr),
      })
    end
    node = node:parent()
  end
  return results
end

local function has_diagnostic_on_line(bufnr, row)
  return #vim.diagnostic.get(bufnr, { lnum = row }) > 0
end

local function set_hint_highlight()
  vim.api.nvim_set_hl(0, "FunctionContextHint", {
    fg = "#B3FBFE",
    bold = true,
  })
end

local function clear_render(winid)
  local cache = last_render[winid]
  if cache and cache.bufnr and vim.api.nvim_buf_is_valid(cache.bufnr) and cache.id then
    pcall(vim.api.nvim_buf_del_extmark, cache.bufnr, ns, cache.id)
  end
  last_render[winid] = nil
end

local function render(winid, bufnr, row, col)
  local cache = last_render[winid]

  local stack = current_function_stack(bufnr, row, col)
  if not stack or #stack == 0 then
    clear_render(winid)
    return
  end

  local parts = {}
  for _, entry in ipairs(stack) do
    parts[#parts + 1] = entry.label .. " " .. entry.name
  end
  local gap = string.rep(" ", vim.bo[bufnr].tabstop * 4)
  local text = gap .. "=> " .. table.concat(parts, " -> ")

  -- Keep the existing extmark when movement does not change its content.
  if cache and cache.bufnr == bufnr and cache.row == row and cache.text == text then
    return
  end

  if cache and cache.bufnr ~= bufnr then
    clear_render(winid)
    cache = nil
  end

  local pos = has_diagnostic_on_line(bufnr, row) and "right_align" or "eol"

  local opts = {
    virt_text = { { text, "FunctionContextHint" } },
    virt_text_pos = pos,
    hl_mode = "combine",
    priority = 100,
  }
  if cache and cache.id then
    opts.id = cache.id
  end
  local id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, opts)
  last_render[winid] = { bufnr = bufnr, row = row, text = text, id = id }
end

function M.update()
  timer:stop()
  timer:start(
    DEBOUNCE_MS,
    0,
    vim.schedule_wrap(function()
      local winid = vim.api.nvim_get_current_win()
      local bufnr = vim.api.nvim_get_current_buf()

      if vim.bo[bufnr].buftype ~= "" then
        clear_render(winid)
        return
      end

      local cursor = vim.api.nvim_win_get_cursor(0)
      local row = cursor[1] - 1
      local col = cursor[2]

      local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
      if not line then
        return
      end

      render(winid, bufnr, row, col)
    end)
  )
end

function M.setup()
  local group = vim.api.nvim_create_augroup("FunctionContextHint", { clear = true })
  set_hint_highlight()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = set_hint_highlight,
  })
  local supported = {}
  for ft in pairs(FT_LABELS) do
    supported[ft] = true
  end
  for ft in pairs(METHOD_LABELS) do
    supported[ft] = true
  end

  local attached = {}
  local function attach(bufnr)
    if attached[bufnr] then
      return
    end
    attached[bufnr] = true
    vim.api.nvim_create_autocmd(
      { "BufEnter", "CursorMoved", "CursorMovedI", "TextChanged", "TextChangedI" },
      { group = group, buffer = bufnr, callback = M.update }
    )
  end

  local filetypes = vim.tbl_keys(supported)
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = filetypes,
    callback = function(ev)
      attach(ev.buf)
    end,
  })

  -- Tree-sitter can load after FileType for the first buffer, so include any
  -- supported buffers that are already open when this module is initialized.
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and supported[vim.bo[bufnr].filetype] then
      attach(bufnr)
    end
  end

  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      clear_render(tonumber(ev.match))
    end,
  })
  M.update()
end

return M
