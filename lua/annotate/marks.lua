local M = {
  ns = vim.api.nvim_create_namespace("annotate"),
  box_ns = vim.api.nvim_create_namespace("annotate.box"),
  strip_ns = vim.api.nvim_create_namespace("annotate.strip"),
  ---format is bufnr: { annotation id: extmark id }
  ---@type table<integer, table<string, integer>>
  tracked = {},
}

local config = require("annotate.config")
local sources = require("annotate.sources")
local store = require("annotate.store")

---@param annotation annotate.Annotation
---@return annotate.Type
function M.type(annotation)
  return config.type(annotation.type)
    or { key = annotation.type, name = annotation.type, icon = "?", hl = "Comment", reaches = { "here" }, export = { prompt = "" }, external = { prompt = "" } }
end

--- How far the annotation reaches, its type's default when it has no reach of its own.
---@param annotation annotate.Annotation
---@return string
function M.reach(annotation)
  return annotation.reach or M.type(annotation).reaches[1]
end

---@param t annotate.Type
---@param part string
---@return string
function M.hl(t, part)
  return ("Annotate%s%s"):format((t.key:gsub("^%l", string.upper)), part)
end

---@param t annotate.Type
---@return string
function M.line_hl(t)
  return M.hl(t, "Line")
end

function M.highlights()
  local blend = config.options.marks.blend
  local bg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg

  for _, t in ipairs(config.options.types) do
    local fg = vim.api.nvim_get_hl(0, { name = t.hl, link = false }).fg

    if fg and bg then
      local blended = 0
      for _, base in ipairs({ 0x10000, 0x100, 1 }) do
        blended = blended + math.floor(math.floor(fg / base) % 0x100 * blend + math.floor(bg / base) % 0x100 * (1 - blend)) * base
      end

      vim.api.nvim_set_hl(0, M.line_hl(t), { bg = blended, default = true })
    else
      vim.api.nvim_set_hl(0, M.line_hl(t), { link = "CursorLine", default = true })
    end

    vim.api.nvim_set_hl(0, M.hl(t, "Border"), { link = t.hl, default = true })
    vim.api.nvim_set_hl(0, M.hl(t, "Title"), fg and { fg = fg, bold = true, default = true } or { link = t.hl, default = true })
    -- A transparent Normal has no background to draw the text of the badge in, so it falls back to one matching 'background'.
    local ink = bg or (vim.o.background == "light" and 0xffffff or 0x000000)
    vim.api.nvim_set_hl(0, M.hl(t, "Badge"), fg and { fg = ink, bg = fg, bold = true, default = true } or { link = "PmenuSel", default = true })
  end
end

--- Splits a line of text into pieces of at most the width in cells, breaking after the last space that fits.
---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
  local chars = vim.fn.split((text:gsub("\t", "    ")), "\\zs")
  local lines, first = {}, 1

  while first <= #chars do
    local last, space, cells = first - 1, nil, 0
    while last < #chars do
      local size = vim.fn.strdisplaywidth(chars[last + 1])
      if cells + size > width and last >= first then
        break
      end

      last, cells = last + 1, cells + size
      if chars[last]:match("%s") then
        space = last
      end
    end

    if last < #chars and space then
      last = space
    end

    table.insert(lines, (table.concat(chars, "", first, last):gsub("%s+$", "")))
    first = last + 1
  end

  return #lines > 0 and lines or { "" }
end

--- Virtual lines of the box drawing the note, its text wrapped to fit the width.
---@param annotation annotate.Annotation
---@param indent integer
---@param width integer cells the box may take after the indent
---@return table[]
function M.box(annotation, indent, width)
  local t = M.type(annotation)
  local title = config.options.marks.box.title(annotation, t, M.reach(annotation))
  local border = M.hl(t, "Border")

  local text = {}
  for _, line in ipairs(vim.split(annotation.text, "\n", { plain = true })) do
    vim.list_extend(text, M.wrap(line, math.max(width - 4, 1)))
  end

  local inner = vim.fn.strdisplaywidth(title) + 2
  for _, line in ipairs(text) do
    inner = math.max(inner, vim.fn.strdisplaywidth(line))
  end

  local c = annotation.line == 0 and { "╔", "═", "╗", "║", "╚", "╝" } or { "┌", "─", "┐", "│", "└", "┘" }
  local pad = string.rep(" ", indent)
  local lines = {
    { { pad }, { c[1] .. c[2] .. " ", border }, { title, M.hl(t, "Title") }, { " " .. c[2]:rep(inner - vim.fn.strdisplaywidth(title) - 1) .. c[3], border } },
  }
  for _, line in ipairs(text) do
    table.insert(lines, { { pad }, { c[4], border }, { " " .. line .. (" "):rep(inner - vim.fn.strdisplaywidth(line)) .. " ", M.line_hl(t) }, { c[4], border } })
  end
  table.insert(lines, { { pad }, { c[5] .. c[2]:rep(inner + 2) .. c[6], border } })

  return lines
end

--- Draws the annotations of the buffer's location and starts tracking their lines.
---@param bufnr integer
function M.render(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(bufnr, M.box_ns, 0, -1)
  M.tracked[bufnr] = {}

  local location = sources.resolve(bufnr, 1, 1)
  if not location then
    return
  end

  local cfg = config.options.marks
  local count = vim.api.nvim_buf_line_count(bufnr)
  local compared = sources.find(bufnr).name == "diffview" or vim.iter(vim.fn.win_findbuf(bufnr)):any(function(win)
    return vim.wo[win].diff
  end)
  local boxed = cfg.box.enabled and (cfg.box.diff or not compared)
  local info = vim.fn.getwininfo(vim.fn.bufwinid(bufnr))[1]
  local width = info and info.width - info.textoff or vim.o.columns
  ---format is "row:above": { row, above, virtual lines }
  ---@type table<string, { [1]: integer, [2]: boolean, [3]: table[] }>
  local boxes = {}

  ---@param annotation annotate.Annotation
  local function box(annotation)
    local above = annotation.line == 0 or cfg.box.position == "above" and annotation.line > 1
    local row = annotation.line == 0 and 0 or (above and annotation.line or annotation.line_end or annotation.line) - 1
    local indent = annotation.line == 0 and 0 or vim.api.nvim_buf_call(bufnr, function()
      return vim.fn.indent(annotation.line)
    end)
    indent = math.min(indent, math.max(width - 40, 0))

    local key = ("%d:%s"):format(row, above)
    boxes[key] = boxes[key] or { row, above, {} }
    vim.list_extend(boxes[key][3], M.box(annotation, indent, width - indent - 1))
  end

  for _, annotation in ipairs(store.for_file(location.file, location.rev)) do
    local t = M.type(annotation)
    local virt_text = not boxed and cfg.virtual_text and { { cfg.virtual_text_format(annotation, t, M.reach(annotation)), t.hl } } or nil

    if boxed and (annotation.line_end or annotation.line) <= count then
      box(annotation)
    end

    if annotation.line == 0 then
      vim.api.nvim_buf_set_extmark(bufnr, M.ns, 0, 0, {
        priority = cfg.priority,
        sign_text = cfg.sign and t.icon or nil,
        sign_hl_group = cfg.sign and t.hl or nil,
        virt_lines = virt_text and { virt_text },
        virt_lines_above = virt_text and true,
      })
    elseif (annotation.line_end or annotation.line) <= count then
      M.tracked[bufnr][annotation.id] = vim.api.nvim_buf_set_extmark(bufnr, M.ns, annotation.line - 1, 0, {
        priority = cfg.priority,
        end_row = (annotation.line_end or annotation.line) - 1,
        sign_text = cfg.sign and t.icon or nil,
        sign_hl_group = cfg.sign and t.hl or nil,
        line_hl_group = cfg.line_highlight and M.line_hl(t) or nil,
        virt_text = virt_text,
        virt_text_pos = virt_text and "eol",
      })
    end
  end

  for _, b in pairs(boxes) do
    vim.api.nvim_buf_set_extmark(bufnr, M.box_ns, b[1], 0, {
      priority = cfg.priority,
      virt_lines = b[3],
      virt_lines_above = b[2],
    })
  end

  local top = boxes["0:true"]
  local tabpages = {}
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if top then
      M.reveal(win, #top[3])
    end
    if vim.wo[win].diff then
      tabpages[vim.api.nvim_win_get_tabpage(win)] = true
    end
  end
  for tabpage in pairs(tabpages) do
    M.align(tabpage)
  end
end

--- Scrolls a window at the top of its buffer to show the lines above the first line, which are only drawn as filler
--- and stay hidden in a window scrolled to its top until told to.
---@param win integer
---@param count integer
function M.reveal(win, count)
  vim.api.nvim_win_call(win, function()
    if vim.fn.winsaveview().topline == 1 then
      vim.fn.winrestview({ topfill = count })
    end
  end)
end

--- The line of the other side of a diff a line lines up with after it, through the hunks of the diff between the two sides.
--- A line inside a changed block lines up with the end of the block on the other side.
---@param hunks integer[][] `{ start_a, count_a, start_b, count_b }` as `vim.text.diff` gives them, a count of 0 inserting after its start
---@param line integer 1-based, 0 for above the first line
---@return integer
function M.counterpart(hunks, line)
  local offset = 0
  for _, hunk in ipairs(hunks) do
    local start_a, count_a, start_b, count_b = unpack(hunk)
    local last_a = count_a == 0 and start_a or start_a + count_a - 1
    local last_b = count_b == 0 and start_b or start_b + count_b - 1

    if line < (count_a == 0 and start_a + 1 or start_a) then
      break
    elseif count_a > 0 and line <= last_a then
      return last_b
    end

    offset = last_b - last_a
  end

  return line + offset
end

--- Pads every other window of the diff with blank lines as tall as the boxes of each window, at the line they line up with,
--- since diff mode does not count virtual lines and a box on one side would push the sides out of line.
---@param tabpage integer
function M.align(tabpage)
  local wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabpage)) do
    if vim.wo[win].diff then
      wins[vim.api.nvim_win_get_buf(win)] = win
    end
  end
  for bufnr in pairs(wins) do
    vim.api.nvim_buf_clear_namespace(bufnr, M.strip_ns, 0, -1)
  end

  local diff = vim.text and vim.text.diff or vim.diff
  local function text(bufnr)
    return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n") .. "\n"
  end

  local tops = {}
  for source in pairs(wins) do
    local boxes = vim.api.nvim_buf_get_extmarks(source, M.box_ns, 0, -1, { details = true })
    for target in pairs(#boxes > 0 and wins or {}) do
      if target ~= source then
        local hunks = diff(text(source), text(target), { result_type = "indices" })
        local count = vim.api.nvim_buf_line_count(target)

        for _, box in ipairs(boxes) do
          local details = box[4]
          local line = math.min(M.counterpart(hunks, details.virt_lines_above and box[2] or box[2] + 1), count)
          local height = #details.virt_lines

          vim.api.nvim_buf_set_extmark(target, M.strip_ns, math.max(line - 1, 0), 0, {
            virt_lines = vim.tbl_map(function()
              return { { "" } }
            end, details.virt_lines),
            virt_lines_above = line == 0,
          })
          if line == 0 then
            tops[target] = (tops[target] or 0) + height
          end
        end
      end
    end
  end

  for bufnr, height in pairs(tops) do
    M.reveal(wins[bufnr], height)
  end
end

--- Renders every buffer shown in a window.
function M.refresh()
  local seen = {}

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(win)
    if not seen[bufnr] then
      seen[bufnr] = true
      M.render(bufnr)
    end
  end
end

--- Writes the lines the tracked extmarks moved to back to the store.
---@param bufnr integer
---@return integer moved
function M.sync(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  local moved = 0

  for id, extmark in pairs(M.tracked[bufnr] or {}) do
    local annotation = store.get(id)
    local position = vim.api.nvim_buf_get_extmark_by_id(bufnr, M.ns, extmark, { details = true })

    if annotation and position[1] then
      local line = position[1] + 1
      local line_end = position[3].end_row and position[3].end_row + 1 or line

      if line ~= annotation.line or (line_end > line and line_end or nil) ~= annotation.line_end then
        annotation.line = line
        annotation.line_end = line_end > line and line_end or nil
        moved = moved + 1
      end
    end
  end

  if moved > 0 then
    store.save()
  end

  return moved
end

--- Removes all marks from every buffer.
function M.clear()
  M.tracked = {}

  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
    vim.api.nvim_buf_clear_namespace(bufnr, M.box_ns, 0, -1)
    vim.api.nvim_buf_clear_namespace(bufnr, M.strip_ns, 0, -1)
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("annotate", { clear = true })

  M.highlights()

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = M.highlights,
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(event)
      M.render(event.buf)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "DiffviewDiffBufWinEnter",
    callback = M.refresh,
  })

  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "wrap the boxes to the new window widths",
    callback = M.refresh,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(event)
      M.sync(event.buf)
      M.render(event.buf)
    end,
  })

  vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter" }, {
    group = group,
    desc = "reload the store when the branch changed",
    callback = function()
      require("annotate.store").load()
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      M.tracked[event.buf] = nil
    end,
  })
end

return M
