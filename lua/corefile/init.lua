local ansi = require("corefile.ansi")

local progress = { idx = -1 }

local M = {
  job = nil,
  job_status = nil,
  mode = "console",
  co = nil,
  progress = progress,
  pending = "",
  console_tail = "",
  console_state = nil,
  ansi_state = nil,
}

function progress:start()
  if self.client_id and vim.lsp.get_client_by_id(self.client_id) then
    return
  end
  self.client_id = vim.lsp.start({
    name = "Corefile",
    cmd = { "tail", "-f", "/dev/null" },
    root_dir = vim.loop.cwd(),
  })
end

function progress:stop()
  local client = vim.lsp.get_client_by_id(self.client_id)
  if client then
    client:stop()
  end
  self.idx = -1
  self.client_id = nil
end

function progress:emit(ev)
  if self.client_id == nil then
    return
  end
  self.idx = self.idx + 1
  ev.percentage = ev.percentage or math.floor(100 * self.idx / (self.idx + 1))
  vim.api.nvim_exec_autocmds("LspProgress", {
    data = {
      client_id = self.client_id,
      params = {
        token = "load-corefile-progress",
        value = {
          kind = ev.kind,
          title = ev.title,
          message = ev.message,
          percentage = ev.percentage,
        },
      },
    },
  })
end

local START_MARKERS = {
  { marker = "__frame__ start", target = "frame" },
  { marker = "__locals__ start", target = "locals" },
  { marker = "__args__ start", target = "args" },
}

local function partial_marker_suffix_len(s)
  local keep = 0
  for _, item in ipairs(START_MARKERS) do
    local marker = item.marker
    local max_len = math.min(#marker - 1, #s)
    for len = max_len, 1, -1 do
      if s:sub(-len) == marker:sub(1, len) then
        if len > keep then
          keep = len
        end
        break
      end
    end
  end
  return keep
end

local function reset_panel(view, panel, title)
  local bufnr = panel.bufnr
  vim.api.nvim_buf_clear_namespace(bufnr, view.ns, 0, -1)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { title, "" })
  vim.api.nvim_buf_set_extmark(bufnr, view.ns, 0, 0, {
    end_row = 0,
    end_col = #title,
    hl_group = "Title",
  })
end

local function clip_spans(raw_spans, raw_start, raw_end, dest_start)
  local result = {}
  for _, span in ipairs(raw_spans) do
    local s = math.max(span.start, raw_start)
    local e = math.min(span.finish, raw_end)
    if s < e then
      result[#result + 1] = {
        start = s - raw_start + dest_start,
        finish = e - raw_start + dest_start,
        hl = span.hl,
      }
    end
  end
  return result
end

local function extend_spans(dst, src)
  for _, span in ipairs(src) do
    dst[#dst + 1] = span
  end
end

local function strip_prompts(raw)
  raw = raw:gsub("\r", "")
  return (raw:gsub("%(gdb%)%s*", ""))
end

local function flush_locals_or_args(kind, view, raw)
  raw = strip_prompts(raw)
  local segments = ansi.parse(raw)
  local panel = view[kind]
  ansi.append(panel.bufnr, view.ns, segments)
end

local function flush_frame(view, raw)
  raw = strip_prompts(raw)
  local segments = ansi.parse(raw)
  local plain, raw_spans = ansi.plain_and_spans(segments)

  local function_name, filename, code_str =
    plain:match("#%d+ .* in (.*) %(.*at (.*):%d*\n(.*)")
  if filename == nil then
    filename = plain:match(" from (.*)\n+") or plain:match(" from ([^\n]*)$")
  end
  if filename == nil then
    function_name, filename, code_str =
      plain:match("#%d+%s*(.*) %(.*at (.*):%d*\n(.*)")
  end

  local hash_pos = plain:find("#%d+")
  local fn_start, fn_end
  if function_name and function_name ~= "" then
    local marker = " in " .. function_name .. " ("
    local p = plain:find(marker, 1, true)
    if p then
      fn_start = p - 1 + 4
    elseif hash_pos then
      local _, _, pos = plain:find("#%d+%s*()", hash_pos)
      if
        pos
        and plain:sub(pos, pos + #function_name - 1) == function_name
      then
        fn_start = pos - 1
      end
    end
    if fn_start then
      fn_end = fn_start + #function_name
    end
  end

  local file_start, file_end
  if filename and filename ~= "" then
    local p = plain:find(" at " .. filename, 1, true)
    if p then
      file_start = p - 1 + 4
    else
      p = plain:find(" from " .. filename, 1, true)
      if p then
        file_start = p - 1 + 6
      else
        p = plain:find(filename, 1, true)
        if p then
          file_start = p - 1
        end
      end
    end
    if file_start then
      file_end = file_start + #filename
    end
  end

  local code_start
  if code_str and #code_str > 0 and hash_pos then
    local nl = plain:find("\n", hash_pos, true)
    if nl then
      code_start = nl
    end
  end

  local text = ""
  local display_spans = {}
  if code_str then
    local fn_text = function_name or ""
    local file_text = filename or ""
    local line1 = "(" .. fn_text .. ") ▸ " .. file_text
    text = line1 .. "\n  " .. code_str
    if function_name and fn_start then
      extend_spans(display_spans, clip_spans(raw_spans, fn_start, fn_end, 1))
    end
    if filename and file_start then
      local file_col = #line1 - #file_text
      extend_spans(
        display_spans,
        clip_spans(raw_spans, file_start, file_end, file_col)
      )
    end
    if code_start and #code_str > 0 then
      local code_col = #line1 + 1 + 2
      extend_spans(
        display_spans,
        clip_spans(raw_spans, code_start, code_start + #code_str, code_col)
      )
    end
  elseif filename then
    text = "▸ " .. filename
    if file_start then
      extend_spans(
        display_spans,
        clip_spans(raw_spans, file_start, file_end, 4)
      )
    end
  end
  ansi.append_plain(view.frame.bufnr, view.ns, text, display_spans)
end

local GDB_PROMPT = "(gdb) "

local function filter_console_prompt(self, text)
  local buf = self.console_tail .. text
  self.console_tail = ""
  local saw_prompt = false
  while #buf >= #GDB_PROMPT and buf:sub(-#GDB_PROMPT) == GDB_PROMPT do
    buf = buf:sub(1, #buf - #GDB_PROMPT)
    saw_prompt = true
  end
  if not saw_prompt then
    for len = math.min(#GDB_PROMPT - 1, #buf), 1, -1 do
      if buf:sub(-len) == GDB_PROMPT:sub(1, len) then
        self.console_tail = buf:sub(-len)
        buf = buf:sub(1, #buf - len)
        break
      end
    end
  end
  return buf, saw_prompt
end

local function write_console(self, view, text, saw_prompt)
  if text ~= "" then
    local segments = ansi.feed(self.ansi_state, text)
    ansi.append_prompt(
      view.console.bufnr,
      view.ns,
      segments,
      self.console_state
    )
  end
  if self.mode == "console-cmd" then
    local line_count = vim.api.nvim_buf_line_count(view.console.bufnr)
    local last = vim.api.nvim_buf_get_lines(
      view.console.bufnr,
      line_count - 1,
      line_count,
      false
    )[1] or ""
    vim.api.nvim_win_set_cursor(view.console.winid, {
      line_count,
      #last,
    })
  elseif self.mode == "console" and (text ~= "" or saw_prompt) then
    if saw_prompt then
      self.progress:emit({
        kind = "end",
        percentage = 100,
        message = "",
        title = "Done",
      })
    else
      self.progress:emit({
        kind = "report",
        message = "",
        title = "Loading",
      })
    end
  end
end

local function handle_console_text(self, view, text)
  if self.mode == "refresh" then
    return
  end
  local clean, saw_prompt = filter_console_prompt(self, text)
  write_console(self, view, clean, saw_prompt)
end

local function process_stream(self, view, buffers)
  while #self.pending > 0 do
    local mode = self.mode
    if mode == "frame" or mode == "locals" or mode == "args" then
      local end_marker = "__" .. mode .. "__ end"
      buffers[mode] = buffers[mode] .. self.pending
      self.pending = ""
      local s, e = buffers[mode]:find(end_marker, 1, true)
      if not s then
        break
      end
      local content = buffers[mode]:sub(1, s - 1)
      self.pending = buffers[mode]:sub(e + 1)
      buffers[mode] = ""
      if mode == "frame" then
        flush_frame(view, content)
      else
        flush_locals_or_args(mode, view, content)
      end
      self.mode = "refresh"
      if self.co then
        coroutine.resume(self.co)
      end
    else
      local best_pos, best_marker
      for _, item in ipairs(START_MARKERS) do
        local pos = self.pending:find(item.marker, 1, true)
        if pos and (not best_pos or pos < best_pos) then
          best_pos = pos
          best_marker = item
        end
      end
      if best_pos then
        local before = self.pending:sub(1, best_pos - 1)
        if before ~= "" then
          handle_console_text(self, view, before)
        end
        self.pending = self.pending:sub(best_pos + #best_marker.marker)
        self.mode = best_marker.target
        buffers[best_marker.target] = ""
      else
        local keep = partial_marker_suffix_len(self.pending)
        local cut = #self.pending - keep
        if cut > 0 then
          local part = self.pending:sub(1, cut)
          self.pending = self.pending:sub(cut + 1)
          handle_console_text(self, view, part)
        end
        break
      end
    end
  end
end

local function render(self, data, view, buffers)
  if not data or data == "" then
    return
  end
  self.pending = self.pending .. data
  process_stream(self, view, buffers)
end

function M:layout()
  local Split = require("nui.split")
  local Layout = require("nui.layout")
  local source = {
    winid = vim.api.nvim_get_current_win(),
    bufnr = vim.api.nvim_get_current_buf(),
  }

  local win_options = {
    number = false,
    signcolumn = "no",
    winfixbuf = true,
    cursorline = false,
  }
  local locals = Split({ win_options = win_options })
  local args = Split({ win_options = win_options })
  local frame = Split({ win_options = win_options })
  local console = Split({
    enter = false,
    win_options = vim.tbl_deep_extend(
      "force",
      win_options,
      { cursorline = true }
    ),
  })

  local view = {
    console = console,
    locals = locals,
    args = args,
    frame = frame,
    source = source,
    ns = vim.api.nvim_create_namespace("corefile_ansi"),
  }

  vim.bo[console.bufnr].buftype = "prompt"
  vim.fn.prompt_setprompt(console.bufnr, GDB_PROMPT)
  vim.fn.prompt_setcallback(console.bufnr, function(text)
    self.mode = "console-cmd"
    if self.console_state then
      self.console_state.open = false
    end
    if self.job then
      vim.fn.chansend(self.job, text .. "\n")
    end
  end)

  local console_component = Layout(
    {
      relative = { type = "win", id = source.winid },
      position = "bottom",
      size = "50%",
    },

    Layout.Box({
      Layout.Box(console, { size = "100%" }),
    }, { dir = "row" })
  )

  local watch_component = Layout(
    {
      relative = "editor",
      position = "left",
      size = "30%",
    },
    Layout.Box({
      Layout.Box(locals, { size = "35%" }),
      Layout.Box(args, { size = "35%" }),
      Layout.Box(frame, { size = "30%" }),
    }, { dir = "col" })
  )

  for _, comp in pairs({ console, locals, args, frame }) do
    comp:on(require("nui.utils.autocmd").event.WinClosed, function()
      self.progress:stop()
      self.job_status = false
      if self.job then
        vim.fn.jobstop(self.job)
        self.job = nil
      end
      console_component:unmount()
      watch_component:unmount()
    end)
  end

  console:map("n", "<cr>", function()
    self.mode = "refresh"
    reset_panel(view, frame, "Frame")
    reset_panel(view, locals, "Locals")
    reset_panel(view, args, "Args")
    local line = vim.api.nvim_get_current_line()
    local frame_num, filename, lnum =
      line:match("#(%d+) .* in .* at (.*):(%d+)")
    frame_num = frame_num and frame_num or line:match("#(%d+) .* from .*")
    if frame_num == nil then
      frame_num, filename, lnum = line:match("#(%d+) .* at (.*):(%d+)")
    end

    filename = (
      filename
      and (not vim.startswith(filename, "/"))
      and self.src_dir
    )
        and vim.fs.joinpath(self.src_dir, filename)
      or filename

    -- Display source code
    if filename and vim.fn.filereadable(filename) == 1 then
      local bufnr = vim.fn.bufnr(filename)
      if bufnr == -1 then
        bufnr = vim.fn.bufadd(filename)
      end

      vim.fn.bufload(bufnr)
      vim.api.nvim_win_set_buf(source.winid, bufnr)
      vim.api.nvim_win_set_cursor(source.winid, { tonumber(lnum), 0 })
      vim.wo[source.winid].cursorline = true
    else
      vim.api.nvim_win_set_buf(source.winid, source.bufnr)
    end

    coroutine.wrap(function()
      self.co = assert(coroutine.running())
      if self.job then
        vim.fn.chansend(self.job, "echo __frame__ start\n")
        vim.fn.chansend(self.job, ("frame %s\n"):format(frame_num))
        vim.fn.chansend(self.job, "echo __frame__ end\n")
        coroutine.yield()

        vim.fn.chansend(self.job, "echo __locals__ start\n")
        vim.fn.chansend(self.job, "info locals\n")
        vim.fn.chansend(self.job, "echo __locals__ end\n")
        coroutine.yield()

        vim.fn.chansend(self.job, "echo __args__ start\n")
        vim.fn.chansend(self.job, "info args\n")
        vim.fn.chansend(self.job, "echo __args__ end\n")
        coroutine.yield()
      end
    end)()
  end, { noremap = true })

  vim.schedule(function()
    watch_component:mount()
    vim.api.nvim_set_current_win(source.winid)
    console_component:mount()
    local win_ns = vim.api.nvim_create_namespace("console_ns")
    vim.api.nvim_set_hl(win_ns, "CursorLine", { bold = true })
    vim.api.nvim_win_set_hl_ns(console.winid, win_ns)
    vim.api.nvim_set_current_win(console.winid)
  end)
  return view
end

function M.setup(opts)
  M = vim.tbl_deep_extend("force", M, opts)
  vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = M.pattern,
    callback = function(args)
      local core = args.file
      M:gdb_start(core)
    end,
  })
end

function M:gdb_start(core)
  self.progress:start()
  local env_file = vim.fs.joinpath(vim.uv.cwd(), self.config_name)
  self.mode = "console"
  self.pending = ""
  self.console_tail = ""
  self.console_state = { open = false }
  self.ansi_state = ansi.new()
  self.job_status = false
  local view = self:layout()

  return coroutine.wrap(function()
    local co = assert(coroutine.running())
    vim.uv.fs_open(env_file, "r", 438, function(err, fd)
      if err and vim.startswith(err, "ENOENT") then
        coroutine.resume(co, fd)
        return
      end
      assert(not err, err)
      coroutine.resume(co, fd)
    end)
    local fd = coroutine.yield()

    if fd == nil then
      return
    end

    vim.uv.fs_fstat(fd, function(err, stat)
      assert(not err)
      coroutine.resume(co, stat.size)
    end)
    local size = coroutine.yield()
    if size == 0 then
      return
    end

    vim.uv.fs_read(fd, size, 0, function(err, data)
      assert(not err)
      vim.uv.fs_close(fd)
      local lines = vim.split(data, "\n")
      for _, line in ipairs(lines) do
        if line:find("^ELF") then
          self.elf = line:sub(#"ELF" + 2, #line)
        end
        if line:find("^SRC_DIR") then
          self.src_dir = line:sub(#"SRC_DIR" + 2, #line)
        end
      end
      coroutine.resume(co, true)
    end)
    coroutine.yield()

    local buffers = {
      locals = "",
      args = "",
      frame = "",
    }

    local function on_output(_, data)
      if not self.job_status or not data then
        return
      end
      local chunk = table.concat(data, "\n")
      if chunk == "" then
        return
      end
      render(self, chunk, view, buffers)
    end

    local cmd = {
      "sh",
      "-c",
      'stty -echo -onlcr 2>/dev/null; exec "$@"',
      "sh",
      "gdb",
      self.elf,
      core,
      "-iex",
      "set debuginfod enabled off",
      "-iex",
      "set pagination off",
      "-ex",
      "set style enabled on",
      "-ex",
      "set editing off",
      "-ex",
      "set width unlimited",
      "-ex",
      "bt",
    }

    vim.schedule(function()
      self.job_status = true
      local job = vim.fn.jobstart(cmd, {
        pty = true,
        on_stdout = vim.schedule_wrap(on_output),
        on_stderr = vim.schedule_wrap(on_output),
        on_exit = function()
          self.job_status = false
          self.job = nil
        end,
      })
      if job <= 0 then
        self.job_status = false
        self.progress:stop()
        vim.notify("corefile: failed to start gdb", vim.log.levels.ERROR)
        return
      end
      self.job = job
    end)
  end)()
end

return M
