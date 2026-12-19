local M = {}

local ESC = "\27"

M.names = {
  "Black",
  "Red",
  "Green",
  "Yellow",
  "Blue",
  "Magenta",
  "Cyan",
  "White",
  "BrightBlack",
  "BrightRed",
  "BrightGreen",
  "BrightYellow",
  "BrightBlue",
  "BrightMagenta",
  "BrightCyan",
  "BrightWhite",
}

M.palette = {
  "#414868",
  "#f7768e",
  "#84a800",
  "#e0af68",
  "#268bd2",
  "#bb9af7",
  "#887ec8",
  "#c0caf5",
  "#565f89",
  "#ff7a93",
  "#b9f27c",
  "#ff9e64",
  "#7aa2f7",
  "#c099ff",
  "#7dcfff",
  "#ffffff",
}

for i, name in ipairs(M.names) do
  vim.api.nvim_set_hl(0, "GdbAnsi" .. name, {
    fg = M.palette[i],
    default = true,
  })
end

local style_group_cache = {}

local function color_hex(color)
  if color.idx then
    return M.palette[color.idx + 1]
  end
  return color.hex
end

local function color256(n)
  n = tonumber(n) or 0
  if n < 16 then
    return { idx = n }
  elseif n < 232 then
    local v = n - 16
    local levels = { 0, 95, 135, 175, 215, 255 }
    local r = levels[math.floor(v / 36) + 1]
    local g = levels[math.floor(v / 6) % 6 + 1]
    local b = levels[v % 6 + 1]
    return { hex = string.format("#%02x%02x%02x", r, g, b) }
  end
  local v = 8 + (n - 232) * 10
  return { hex = string.format("#%02x%02x%02x", v, v, v) }
end

local function color_rgb(r, g, b)
  local function clamp(v)
    v = tonumber(v) or 0
    return math.max(0, math.min(255, v))
  end
  return {
    hex = string.format("#%02x%02x%02x", clamp(r), clamp(g), clamp(b)),
  }
end

local function has_attrs(style)
  return style.bold
    or style.dim
    or style.italic
    or style.underline
    or style.reverse
    or style.strike
end

local function style_group(style)
  if not style.fg and not style.bg and not has_attrs(style) then
    return nil
  end
  if style.fg and style.fg.idx and not style.bg and not has_attrs(style) then
    return "GdbAnsi" .. M.names[style.fg.idx + 1]
  end

  local parts = { "GdbAnsi" }
  if style.fg then
    parts[#parts + 1] = style.fg.idx and ("f" .. style.fg.idx)
      or ("F" .. style.fg.hex:sub(2))
  end
  if style.bg then
    parts[#parts + 1] = style.bg.idx and ("b" .. style.bg.idx)
      or ("B" .. style.bg.hex:sub(2))
  end
  if style.bold then
    parts[#parts + 1] = "bold"
  end
  if style.dim then
    parts[#parts + 1] = "dim"
  end
  if style.italic then
    parts[#parts + 1] = "italic"
  end
  if style.underline then
    parts[#parts + 1] = "ul"
  end
  if style.reverse then
    parts[#parts + 1] = "rev"
  end
  if style.strike then
    parts[#parts + 1] = "strike"
  end
  local key = table.concat(parts, "_")
  if style_group_cache[key] then
    return style_group_cache[key]
  end

  local spec = { default = true }
  if style.fg then
    spec.fg = color_hex(style.fg)
  end
  if style.bg then
    spec.bg = color_hex(style.bg)
  end
  if style.bold then
    spec.bold = true
  end
  if style.dim then
    spec.dim = true
  end
  if style.italic then
    spec.italic = true
  end
  if style.underline then
    spec.underline = true
  end
  if style.reverse then
    spec.reverse = true
  end
  if style.strike then
    spec.strikethrough = true
  end
  vim.api.nvim_set_hl(0, key, spec)
  style_group_cache[key] = key
  return key
end

local function reset_style(style)
  style.fg = nil
  style.bg = nil
  style.bold = false
  style.dim = false
  style.italic = false
  style.underline = false
  style.reverse = false
  style.strike = false
end

local function parse_sgr(style, param_str)
  if param_str == "" then
    reset_style(style)
    return
  end
  local params = {}
  local start = 1
  while true do
    local s = param_str:find(";", start, true)
    if not s then
      params[#params + 1] = tonumber(param_str:sub(start)) or 0
      break
    end
    params[#params + 1] = tonumber(param_str:sub(start, s - 1)) or 0
    start = s + 1
  end

  local i = 1
  while i <= #params do
    local c = params[i]
    if c == 0 then
      reset_style(style)
    elseif c == 1 then
      style.bold = true
    elseif c == 2 then
      style.dim = true
    elseif c == 3 then
      style.italic = true
    elseif c == 4 then
      style.underline = true
    elseif c == 7 then
      style.reverse = true
    elseif c == 9 then
      style.strike = true
    elseif c == 22 then
      style.bold = false
      style.dim = false
    elseif c == 23 then
      style.italic = false
    elseif c == 24 then
      style.underline = false
    elseif c == 27 then
      style.reverse = false
    elseif c == 29 then
      style.strike = false
    elseif c >= 30 and c <= 37 then
      style.fg = { idx = c - 30 }
    elseif c == 38 then
      local mode = params[i + 1]
      if mode == 5 then
        style.fg = color256(params[i + 2])
        i = i + 2
      elseif mode == 2 then
        style.fg = color_rgb(params[i + 2], params[i + 3], params[i + 4])
        i = i + 4
      end
    elseif c == 39 then
      style.fg = nil
    elseif c >= 40 and c <= 47 then
      style.bg = { idx = c - 40 }
    elseif c == 48 then
      local mode = params[i + 1]
      if mode == 5 then
        style.bg = color256(params[i + 2])
        i = i + 2
      elseif mode == 2 then
        style.bg = color_rgb(params[i + 2], params[i + 3], params[i + 4])
        i = i + 4
      end
    elseif c == 49 then
      style.bg = nil
    elseif c >= 90 and c <= 97 then
      style.fg = { idx = c - 90 + 8 }
    elseif c >= 100 and c <= 107 then
      style.bg = { idx = c - 100 + 8 }
    end
    i = i + 1
  end
end

local function parse_escape(buf, i)
  local n = #buf
  if i >= n then
    return nil, true
  end
  local c = buf:sub(i + 1, i + 1)
  if c == "[" then
    local j = i + 2
    while j <= n do
      local b = buf:byte(j)
      if b >= 0x40 and b <= 0x7e then
        return {
          csi = true,
          params = buf:sub(i + 2, j - 1),
          final = buf:sub(j, j),
          finish = j,
        },
          false
      elseif b >= 0x20 and b <= 0x3f then
        j = j + 1
      else
        return { csi = false, finish = j - 1 }, false
      end
    end
    return nil, true
  elseif c == "]" then
    local j = i + 2
    while j <= n do
      local b = buf:byte(j)
      if b == 0x07 then
        return { csi = false, finish = j }, false
      end
      if b == 0x1b and j + 1 <= n and buf:byte(j + 1) == 0x5c then
        return { csi = false, finish = j + 1 }, false
      end
      j = j + 1
    end
    return nil, true
  elseif
    c == "("
    or c == ")"
    or c == "*"
    or c == "+"
    or c == "-"
    or c == "."
    or c == "/"
  then
    if i + 2 > n then
      return nil, true
    end
    return { csi = false, finish = i + 2 }, false
  end
  return { csi = false, finish = i + 1 }, false
end

function M.new()
  return {
    pending = "",
    style = {
      fg = nil,
      bg = nil,
      bold = false,
      dim = false,
      italic = false,
      underline = false,
      reverse = false,
      strike = false,
    },
  }
end

local function add_segment(segments, text, hl)
  if text:find("\r", 1, true) then
    text = text:gsub("\r", "")
  end
  if text == "" then
    return
  end
  segments[#segments + 1] = { text = text, hl = hl }
end

function M.feed(state, chunk)
  local segments = {}
  local buf = state.pending .. chunk
  state.pending = ""
  local n = #buf
  local pos = 1
  local text_start = 1
  while pos <= n do
    local esc = buf:find(ESC, pos, true)
    if not esc then
      break
    end
    local seq, incomplete = parse_escape(buf, esc)
    if incomplete then
      if esc > text_start then
        add_segment(
          segments,
          buf:sub(text_start, esc - 1),
          style_group(state.style)
        )
      end
      state.pending = buf:sub(esc)
      return segments
    end
    if esc > text_start then
      add_segment(
        segments,
        buf:sub(text_start, esc - 1),
        style_group(state.style)
      )
    end
    if seq.csi and seq.final == "m" then
      parse_sgr(state.style, seq.params)
    end
    pos = seq.finish + 1
    text_start = pos
  end
  if text_start <= n then
    add_segment(segments, buf:sub(text_start), style_group(state.style))
  end
  return segments
end

function M.parse(text)
  local state = M.new()
  return M.feed(state, text)
end

function M.plain_and_spans(segments)
  local parts = {}
  local spans = {}
  local offset = 0
  for _, seg in ipairs(segments) do
    if seg.text ~= "" then
      parts[#parts + 1] = seg.text
      if seg.hl then
        spans[#spans + 1] = {
          start = offset,
          finish = offset + #seg.text,
          hl = seg.hl,
        }
      end
      offset = offset + #seg.text
    end
  end
  return table.concat(parts), spans
end

local function apply_spans(bufnr, ns, base_row, base_col, text, spans)
  local line_starts = { 0 }
  for nl in text:gmatch("()\n") do
    line_starts[#line_starts + 1] = nl
  end

  local function line_index_for(offset)
    local idx = 1
    while idx < #line_starts and line_starts[idx + 1] <= offset do
      idx = idx + 1
    end
    return idx
  end

  for _, span in ipairs(spans) do
    local s, e = span.start, span.finish
    while s < e do
      local idx = line_index_for(s)
      local next_start = line_starts[idx + 1]
      local line_end = next_start and (next_start - 1) or #text
      local piece_end = math.min(e, line_end)
      if piece_end > s then
        local row = base_row + idx - 1
        local col_base = idx == 1 and base_col or 0
        local start_col = col_base + (s - line_starts[idx])
        local end_col = col_base + (piece_end - line_starts[idx])
        vim.api.nvim_buf_set_extmark(bufnr, ns, row, start_col, {
          end_row = row,
          end_col = end_col,
          hl_group = span.hl,
        })
      end
      if piece_end >= e then
        break
      end
      s = piece_end + 1
    end
  end
end

function M.append_plain(bufnr, ns, text, spans)
  if text == "" then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local last_row = line_count - 1
  local last = vim.api.nvim_buf_get_lines(bufnr, last_row, line_count, false)[1]
    or ""
  local base_col = #last
  local pieces = vim.split(text, "\n", { plain = true })
  vim.api.nvim_buf_set_text(
    bufnr,
    last_row,
    base_col,
    last_row,
    base_col,
    pieces
  )
  if spans and #spans > 0 then
    apply_spans(bufnr, ns, last_row, base_col, text, spans)
  end
end

function M.append_above_prompt(bufnr, ns, text, spans, state)
  if text == "" then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local prompt_row = line_count - 1
  local ends_nl = text:sub(-1) == "\n"
  local parts = vim.split(text, "\n", { plain = true })
  if ends_nl then
    table.remove(parts)
  end

  local base_row, base_col
  if state.open and line_count > 1 then
    local row = prompt_row - 1
    local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
      or ""
    base_row = row
    base_col = #line
    vim.api.nvim_buf_set_text(bufnr, row, base_col, row, base_col, parts)
  else
    base_row = prompt_row
    base_col = 0
    vim.api.nvim_buf_set_lines(bufnr, prompt_row, prompt_row, false, parts)
  end
  state.open = not ends_nl
  if spans and #spans > 0 then
    apply_spans(bufnr, ns, base_row, base_col, text, spans)
  end
end

function M.append_prompt(bufnr, ns, segments, state)
  local text, spans = M.plain_and_spans(segments)
  M.append_above_prompt(bufnr, ns, text, spans, state)
  return text
end

function M.append(bufnr, ns, segments)
  local text, spans = M.plain_and_spans(segments)
  M.append_plain(bufnr, ns, text, spans)
  return text
end

return M
