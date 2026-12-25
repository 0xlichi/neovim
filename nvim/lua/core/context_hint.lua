local M = {}
local ns = vim.api.nvim_create_namespace("function_context_hint")

local MAX_SEGMENTS = 6
local MAX_NAME_LEN = 30
local DEBOUNCE_MS = 80

local FT_LABELS = {
  python = "def",
  go = "func",
  rust = "fn",
  lua = "function",
  javascript = "function",
  javascriptreact = "function",
  typescript = "function",
  typescriptreact = "function",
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

local DATA_FILETYPES = { "json", "jsonc", "yaml", "toml" }

local function set_of(list)
  local set = {}
  for _, value in ipairs(list) do
    set[value] = true
  end
  return set
end

-- An explicit list: matching the substring "function" would also catch
-- calls (function_call) and C declarators (function_declarator).
local FUNCTION_NODES = set_of({
  "function_definition",
  "function_declaration",
  "function_item",
  "function_expression",
  "generator_function",
  "generator_function_declaration",
  "arrow_function",
  "func_literal",
  "method_declaration",
  "method_definition",
  "method",
  "singleton_method",
  "constructor_declaration",
  "constructor_definition",
  "lambda",
  "lambda_expression",
  "closure_expression",
  "anonymous_function",
  "local_function",
  "proc_declaration",
  "method_def",
  "fun_decl",
})

-- Type and namespace declarations, which carry their own name
local DECLARATIONS = {
  class_definition = "class",
  class_declaration = "class",
  class_specifier = "class",
  class = "class",
  interface_declaration = "interface",
  type_alias_declaration = "type",
  enum_declaration = "enum",
  enum_specifier = "enum",
  enum_item = "enum",
  record_declaration = "record",
  struct_declaration = "struct",
  struct_specifier = "struct",
  struct_item = "struct",
  union_specifier = "union",
  union_item = "union",
  trait_item = "trait",
  impl_item = "impl",
  mod_item = "mod",
  namespace_definition = "namespace",
  module = "module",
}

-- Values that take their name from whatever holds them
local CONTAINERS = {
  object = "object",
  object_type = "type",
  array = "array",
  array_expression = "array",
  array_creation_expression = "array",
  table_constructor = "table",
  dictionary = "dict",
  list = "list",
  set = "set",
  hash = "hash",
  struct_type = "struct",
  interface_type = "interface",
  composite_literal = "struct",
  literal_value = "item",
  struct_expression = "struct",
  initializer_list = "init",
  inline_table = "table",
  table = "table",
  table_array_element = "table",
  block_mapping = "map",
  flow_mapping = "map",
  block_sequence = "list",
  flow_sequence = "list",
}

-- Nodes that sit between a value and its owner
local WRAPPERS = set_of({
  "expression_list",
  "literal_element",
  "block_node",
  "flow_node",
  "block_sequence_item",
  "parenthesized_expression",
  "reference_expression",
  "unary_expression",
  "pointer_type",
  "slice_type",
  "array_type",
  "type_annotation",
})

-- key: value style entries
local KEYED = set_of({
  "pair",
  "keyed_element",
  "field",
  "block_mapping_pair",
  "flow_pair",
  "field_initializer",
  "initializer_pair",
})

local SEQUENCES = set_of({
  "array",
  "array_expression",
  "list",
  "literal_value",
  "initializer_list",
  "block_sequence",
  "flow_sequence",
  "table_constructor",
})

local ROOTS = set_of({ "document", "program", "stream", "source_file", "chunk", "translation_unit" })

-- key: winid, value: { bufnr, text, pos, id }
local last_render = {}

local timer = vim.uv.new_timer()

local function clean_name(node, bufnr)
  local text = vim.treesitter.get_node_text(node, bufnr)
  text = text:gsub("%s+", " ")
  text = text:gsub("^[\"'`](.*)[\"'`]$", "%1")
  if vim.fn.strchars(text) > MAX_NAME_LEN then
    text = vim.fn.strcharpart(text, 0, MAX_NAME_LEN) .. "..."
  end
  return text
end

local function first_field(node, names)
  for _, field in ipairs(names) do
    local found = node:field(field)
    if found and found[1] then
      return found[1]
    end
  end
end

-- Position of child among its siblings: "[0]", "[1]" (1-based for Lua)
local function index_in(parent, child, ft)
  local index = ft == "lua" and 1 or 0
  for sibling in parent:iter_children() do
    if sibling == child then
      break
    end
    -- Lua's keyed fields do not take up a positional index
    local keyed_lua_field = ft == "lua" and sibling:field("name")[1] ~= nil
    if sibling:named() and not sibling:type():find("comment", 1, true) and not keyed_lua_field then
      index = index + 1
    end
  end
  return "[" .. index .. "]"
end

-- The key, index or variable that holds this value
local function owner_name(node, bufnr, ft)
  local child = node
  local parent = child:parent()
  local position = 0 -- which value of `a, b = x, y` this is
  while parent and WRAPPERS[parent:type()] do
    if parent:type() == "expression_list" then
      for i = 0, parent:named_child_count() - 1 do
        if parent:named_child(i) == child then
          position = i
        end
      end
    end
    child = parent
    parent = child:parent()
  end
  if not parent then
    return nil
  end

  local ptype = parent:type()

  if KEYED[ptype] then
    local key = first_field(parent, { "key", "name", "field", "designator" })
    -- TOML pairs and some Go grammar versions have no key field
    if not key and (ptype == "pair" or ptype == "keyed_element") then
      key = parent:named_child(0)
    end
    if key and key ~= child then
      return clean_name(key, bufnr)
    end
    -- A positional Lua field: index it within the surrounding table
    local holder = parent:parent()
    return holder and index_in(holder, parent, ft) or nil
  end

  if SEQUENCES[ptype] then
    return index_in(parent, child, ft)
  end

  local target
  if ptype == "assignment_statement" then
    target = parent:named_child(0)
  else
    target = first_field(parent, { "left", "name", "pattern", "declarator" })
  end
  if target and target ~= child then
    local ttype = target:type()
    if ttype == "variable_list" or ttype == "expression_list" or ttype == "pattern_list" then
      target = target:named_child(position) or target
    end
    return clean_name(target, bufnr)
  end
end

local function composite_label(node)
  local type_node = node:field("type")[1]
  local t = type_node and type_node:type() or ""
  if t == "map_type" then
    return "map"
  elseif t == "slice_type" then
    return "slice"
  elseif t == "array_type" or t == "implicit_length_array_type" then
    return "array"
  end
  return "struct"
end

local function describe_data(node, bufnr, ft)
  local t = node:type()
  local parent = node:parent()

  if DECLARATIONS[t] then
    -- `struct foo *p;` only refers to a type, so require a body
    if t:find("_specifier", 1, true) and not node:field("body")[1] then
      return nil
    end
    local name_node = first_field(node, t == "impl_item" and { "type" } or { "name" })
    local name = name_node and clean_name(name_node, bufnr) or owner_name(node, bufnr, ft)
    if not name then
      return nil
    end
    return { label = DECLARATIONS[t], name = name }
  end

  local label = CONTAINERS[t]
  if not label then
    return nil
  end

  local ptype = parent and parent:type() or ""
  -- A Go literal's braces are already covered by the composite_literal
  if t == "literal_value" and ptype == "composite_literal" then
    return nil
  end
  -- A TypeScript interface or alias body is already covered by its declaration
  if t == "object_type" and (ptype == "interface_declaration" or ptype == "type_alias_declaration") then
    return nil
  end

  if t == "composite_literal" then
    label = composite_label(node)
  end

  local name
  if ft == "toml" and (t == "table" or t == "table_array_element") then
    local key = node:named_child(0)
    name = key and clean_name(key, bufnr) or nil
  else
    name = owner_name(node, bufnr, ft)
  end

  -- The unnamed top-level object or map is noise
  if not name then
    local outer = parent
    while outer and WRAPPERS[outer:type()] do
      outer = outer:parent()
    end
    if not outer or ROOTS[outer:type()] then
      return nil
    end
  end

  return { label = label, name = name }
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
      -- Keep the whole of Lua's `M.go` and `M:go`
      local kind = nodes[1]:type()
      if kind == "dot_index_expression" or kind == "method_index_expression" then
        return clean_name(nodes[1], bufnr)
      end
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

local function current_context_stack(bufnr, row, col)
  -- Data files may not have highlighting on, so make sure the tree is parsed
  local has_parser, parser = pcall(vim.treesitter.get_parser, bufnr)
  if not has_parser or not parser then
    return nil
  end
  pcall(parser.parse, parser)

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
    local entry
    if FUNCTION_NODES[node:type()] then
      entry = { label = get_label(ft, node), name = name_from_node(node, bufnr) }
    else
      entry = describe_data(node, bufnr, ft)
    end
    if entry then
      table.insert(results, 1, entry)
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

  local stack = current_context_stack(bufnr, row, col)
  if not stack or #stack == 0 then
    clear_render(winid)
    return
  end

  local parts = {}
  -- Deeply nested data: keep only the innermost segments
  local first = math.max(1, #stack - MAX_SEGMENTS + 1)
  if first > 1 then
    parts[1] = "..."
  end
  for i = first, #stack do
    local entry = stack[i]
    parts[#parts + 1] = entry.name and (entry.label .. " " .. entry.name) or entry.label
  end
  local gap = string.rep(" ", vim.bo[bufnr].tabstop * 4)
  local text = gap .. "=> " .. table.concat(parts, " -> ")

  if cache and cache.bufnr ~= bufnr then
    clear_render(winid)
    cache = nil
  end

  local pos = has_diagnostic_on_line(bufnr, row) and "right_align" or "eol"

  -- Skip the redraw only if nothing changed. Edits can move the extmark,
  -- so ask Neovim where it is now instead of trusting the cached row.
  if cache and cache.text == text and cache.pos == pos then
    local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, cache.id, {})
    if mark[1] == row then
      return
    end
  end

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
  last_render[winid] = { bufnr = bufnr, text = text, pos = pos, id = id }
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
  local supported = set_of(DATA_FILETYPES)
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
