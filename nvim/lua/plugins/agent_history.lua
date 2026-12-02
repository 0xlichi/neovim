local uv = vim.uv or vim.loop

local M = {}
local store = {}
local diff = {}
local watcher = {}
local ui = {}

local defaults = {
  enabled = true,
  debounce_ms = 150,
  max_revisions = 100,
  max_size = 1024 * 1024,
  ignore = { "/%.git/", "/node_modules/" },
  auto_reload = true,
  record_saves = false,
  diff_against = "current",
}

M.config = vim.deepcopy(defaults)

local function write_file(path, data)
  local f = io.open(path, "wb")
  if not f then
    return false
  end
  f:write(data)
  f:close()
  return true
end

local function slurp(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local data = f:read("*a")
  f:close()
  return data
end

function store.root()
  return vim.fn.stdpath("data") .. "/agent-history"
end

function store.dir(path)
  return store.root() .. "/" .. vim.fn.sha256(path):sub(1, 16)
end

function store.list(path)
  local dir = store.dir(path)
  if vim.fn.isdirectory(dir) == 0 then
    return {}
  end
  local out = {}
  for _, name in ipairs(vim.fn.readdir(dir)) do
    if name:match("%.json$") then
      local raw = slurp(dir .. "/" .. name)
      if raw then
        local ok, meta = pcall(vim.json.decode, raw)
        if ok and type(meta) == "table" then
          meta.dir = dir
          out[#out + 1] = meta
        end
      end
    end
  end
  table.sort(out, function(a, b)
    return a.id > b.id
  end)
  return out
end

function store.content(meta)
  return slurp(meta.dir .. "/" .. meta.id .. ".txt")
end

function store.latest(path)
  return store.list(path)[1]
end

function store.set_known(path, content)
  local dir = store.dir(path)
  vim.fn.mkdir(dir, "p")
  write_file(dir .. "/known.txt", content)
end

function store.get_known(path)
  return slurp(store.dir(path) .. "/known.txt")
end

function store.prune(path, max)
  local revs = store.list(path)
  for i = max + 1, #revs do
    os.remove(revs[i].dir .. "/" .. revs[i].id .. ".json")
    os.remove(revs[i].dir .. "/" .. revs[i].id .. ".txt")
  end
end

function store.add(path, content, info)
  local dir = store.dir(path)
  vim.fn.mkdir(dir, "p")
  local sec, usec = uv.gettimeofday()
  local id = string.format("%012d%06d", sec, usec)
  local meta = {
    id = id,
    path = path,
    time = sec,
    source = info.source,
    added = info.added or 0,
    removed = info.removed or 0,
    size = #content,
  }
  write_file(dir .. "/" .. id .. ".txt", content)
  write_file(dir .. "/" .. id .. ".json", vim.json.encode(meta))
  meta.dir = dir
  store.prune(path, M.config.max_revisions)
  return meta
end

function store.clear(path)
  vim.fn.delete(store.dir(path), "rf")
end

function diff.stats(old, new)
  local ok, hunks = pcall(vim.diff, old, new, { result_type = "indices" })
  if not ok or type(hunks) ~= "table" then
    return 0, 0
  end
  local added, removed = 0, 0
  for _, h in ipairs(hunks) do
    removed = removed + h[2]
    added = added + h[4]
  end
  return added, removed
end

local state = {}
local start_watch

local function stat_key(stat)
  return string.format("%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.size)
end

local function read_disk(path)
  local fd = uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = uv.fs_fstat(fd)
  local data
  if stat then
    data = uv.fs_read(fd, stat.size, 0)
  end
  uv.fs_close(fd)
  return data, stat
end

local function is_text(data)
  return data ~= nil and not data:find("\0", 1, true)
end

local function resolve(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  if vim.bo[buf].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return nil
  end
  local path = vim.fs.normalize(vim.fn.fnamemodify(name, ":p"))
  for _, pat in ipairs(M.config.ignore or {}) do
    if path:find(pat) then
      return nil
    end
  end
  return path
end

local function record(s, content, source)
  if content == s.baseline then
    return false
  end
  local added, removed = diff.stats(s.baseline or "", content)
  store.add(s.path, content, { source = source, added = added, removed = removed })
  store.set_known(s.path, content)
  s.baseline = content
  return true
end

local function stop_watch(s)
  if s.handle then
    pcall(function()
      s.handle:stop()
    end)
    if not s.handle:is_closing() then
      s.handle:close()
    end
    s.handle = nil
  end
end

function watcher.path_of(buf)
  local s = state[buf]
  if s then
    return s.path
  end
  return resolve(buf)
end

function watcher.check(buf)
  local s = state[buf]
  if not s or not M.config.enabled then
    return false
  end
  local stat = uv.fs_stat(s.path)
  if not stat then
    return false
  end
  if not s.handle then
    start_watch(s)
  end
  local key = stat_key(stat)
  if key == s.stat_key then
    return false
  end
  s.stat_key = key
  if stat.size > M.config.max_size then
    return false
  end
  local content = read_disk(s.path)
  if not is_text(content) then
    return false
  end
  local changed = record(s, content, "external")
  if changed and M.config.auto_reload and vim.api.nvim_buf_is_loaded(buf) then
    vim.cmd("silent! checktime " .. buf)
  end
  return changed
end

start_watch = function(s)
  stop_watch(s)
  local h = uv.new_fs_event()
  if not h then
    return
  end
  local ok = h:start(s.path, {}, function(err)
    if err or s.timer:is_closing() then
      return
    end
    s.timer:stop()
    s.timer:start(
      M.config.debounce_ms,
      0,
      vim.schedule_wrap(function()
        if state[s.buf] == s then
          watcher.check(s.buf)
          start_watch(s)
        end
      end)
    )
  end)
  if not ok then
    h:close()
    return
  end
  s.handle = h
end

function watcher.detach(buf)
  local s = state[buf]
  if not s then
    return
  end
  stop_watch(s)
  if s.timer and not s.timer:is_closing() then
    s.timer:stop()
    s.timer:close()
  end
  state[buf] = nil
end

function watcher.attach(buf)
  if not M.config.enabled then
    return
  end
  if state[buf] then
    watcher.check(buf)
    return
  end
  local path = resolve(buf)
  if not path then
    return
  end
  local content, stat = read_disk(path)
  if not stat or stat.size > M.config.max_size or not is_text(content) then
    return
  end
  local s = { buf = buf, path = path, stat_key = stat_key(stat), timer = uv.new_timer() }
  state[buf] = s
  local known = store.get_known(path)
  if not known then
    local latest = store.latest(path)
    known = latest and store.content(latest)
  end
  if known then
    s.baseline = known
    record(s, content, "offline")
  else
    s.baseline = content
    store.add(path, content, { source = "initial", added = 0, removed = 0 })
    store.set_known(path, content)
  end
  start_watch(s)
end

function watcher.on_write(buf)
  if not M.config.enabled then
    return
  end
  local path = resolve(buf)
  if not path then
    return
  end
  local s = state[buf]
  if s and s.path ~= path then
    watcher.detach(buf)
    s = nil
  end
  if not s then
    watcher.attach(buf)
    return
  end
  local content, stat = read_disk(path)
  if not stat or not is_text(content) then
    return
  end
  s.stat_key = stat_key(stat)
  if M.config.record_saves then
    record(s, content, "nvim")
  else
    s.baseline = content
    store.set_known(path, content)
  end
  start_watch(s)
end

function watcher.check_all()
  for buf in pairs(state) do
    watcher.check(buf)
  end
end

function watcher.detach_all()
  local bufs = {}
  for buf in pairs(state) do
    bufs[#bufs + 1] = buf
  end
  for _, buf in ipairs(bufs) do
    watcher.detach(buf)
  end
end

function watcher.set_enabled(flag)
  M.config.enabled = flag
  if flag then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) then
        watcher.attach(buf)
      end
    end
  else
    watcher.detach_all()
  end
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "agent-history" })
end

local function fmt_time(t)
  return os.date("%Y-%m-%d %H:%M:%S", t)
end

local function fmt_rev(r)
  return string.format("%s  %-8s +%d -%d", fmt_time(r.time), r.source, r.added or 0, r.removed or 0)
end

local function to_lines(content)
  local lines = vim.split(content, "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

local function scratch(lines, ft)
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].filetype = ft
  vim.bo[b].modifiable = false
  vim.bo[b].bufhidden = "wipe"
  return b
end

local function bar(text)
  return (text:gsub("%%", "%%%%"))
end

function ui.restore(buf, rev)
  local content = store.content(rev)
  if not content then
    notify("Revision content is missing", vim.log.levels.ERROR)
    return
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, to_lines(content))
  notify("Restored revision from " .. fmt_time(rev.time) .. ". Save to keep it, or undo to go back.")
end

local function open_diff(buf, revs, idx, mode)
  local rev = revs[idx]
  local content = store.content(rev)
  if not content then
    notify("Revision content is missing", vim.log.levels.ERROR)
    return
  end
  local ft = vim.bo[buf].filetype
  local rev_buf = scratch(to_lines(content), ft)
  local rev_label = "revision " .. fmt_time(rev.time) .. " (" .. rev.source .. ")  r: restore  q: close"

  vim.cmd("tab split")
  local right = vim.api.nvim_get_current_win()
  local left_buf, left_label, right_label
  if mode ~= "prev" then
    vim.api.nvim_win_set_buf(right, buf)
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(right),
      once = true,
      callback = function()
        pcall(vim.api.nvim_win_call, right, function()
          vim.cmd("diffoff")
          vim.cmd("setlocal winbar<")
        end)
      end,
    })
  end

  if mode == "prev" then
    local prev = revs[idx + 1]
    local prev_content = prev and store.content(prev) or ""
    left_buf = scratch(to_lines(prev_content), ft)
    left_label = prev and ("previous " .. fmt_time(prev.time) .. "  q: close") or "empty  q: close"
    vim.api.nvim_win_set_buf(right, rev_buf)
    right_label = rev_label
  else
    left_buf = rev_buf
    left_label = rev_label
    right_label = "current buffer"
  end

  vim.cmd("leftabove vsplit")
  local left = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(left, left_buf)

  vim.wo[left].winbar = bar(left_label)
  vim.wo[right].winbar = bar(right_label)
  for _, w in ipairs({ left, right }) do
    vim.api.nvim_win_call(w, function()
      vim.cmd("diffthis")
    end)
  end

  local function close()
    pcall(vim.cmd, "tabclose")
  end
  for _, b in ipairs({ left_buf, rev_buf }) do
    vim.keymap.set("n", "q", close, { buffer = b, nowait = true })
  end
  vim.keymap.set("n", "r", function()
    ui.restore(buf, rev)
    close()
  end, { buffer = rev_buf, nowait = true })
end

local function revisions_for(buf)
  local path = watcher.path_of(buf)
  if not path then
    notify("This buffer is not a trackable file", vim.log.levels.WARN)
    return nil
  end
  local revs = store.list(path)
  if #revs == 0 then
    notify("No history recorded for this file yet")
    return nil
  end
  return revs
end

function ui.history(buf, mode)
  local revs = revisions_for(buf)
  if not revs then
    return
  end
  vim.ui.select(revs, { prompt = "Agent history", format_item = fmt_rev }, function(item, idx)
    if item then
      open_diff(buf, revs, idx, mode)
    end
  end)
end

function ui.restore_pick(buf)
  local revs = revisions_for(buf)
  if not revs then
    return
  end
  vim.ui.select(revs, { prompt = "Restore revision", format_item = fmt_rev }, function(item)
    if item then
      ui.restore(buf, item)
    end
  end)
end

function ui.clear(buf)
  local path = watcher.path_of(buf)
  if not path then
    return
  end
  store.clear(path)
  notify("History cleared for " .. vim.fn.fnamemodify(path, ":t"))
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", defaults, opts or {})

  if M.config.auto_reload then
    vim.o.autoread = true
  end

  local group = vim.api.nvim_create_augroup("AgentHistory", { clear = true })

  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    callback = function(a)
      watcher.attach(a.buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(a)
      watcher.on_write(a.buf)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "CursorHold", "FileChangedShellPost" }, {
    group = group,
    callback = function(a)
      watcher.check(a.buf)
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      watcher.check_all()
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    callback = function(a)
      watcher.detach(a.buf)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      watcher.detach_all()
    end,
  })

  vim.api.nvim_create_user_command("AgentHistory", function(o)
    local mode = o.args ~= "" and o.args or M.config.diff_against
    ui.history(vim.api.nvim_get_current_buf(), mode)
  end, {
    nargs = "?",
    complete = function()
      return { "current", "prev" }
    end,
  })
  vim.api.nvim_create_user_command("AgentRestore", function()
    ui.restore_pick(vim.api.nvim_get_current_buf())
  end, {})
  vim.api.nvim_create_user_command("AgentHistoryClear", function()
    ui.clear(vim.api.nvim_get_current_buf())
  end, {})
  vim.api.nvim_create_user_command("AgentToggle", function()
    watcher.set_enabled(not M.config.enabled)
    notify("Tracking " .. (M.config.enabled and "enabled" or "disabled"))
  end, {})

  if M.config.enabled then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) then
        watcher.attach(buf)
      end
    end
  end
end

return M
