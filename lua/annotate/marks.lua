local M = {
  ns = vim.api.nvim_create_namespace("annotate"),
  box_ns = vim.api.nvim_create_namespace("annotate.box"),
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
    vim.api.nvim_set_hl(0, M.hl(t, "Badge"), fg and bg and { fg = bg, bg = fg, bold = true, default = true } or { link = "PmenuSel", default = true })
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
  local boxed = cfg.box.enabled and (cfg.box.diff or sources.find(bufnr).name ~= "diffview")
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

  -- Lines above the first line are only drawn as filler, which a window scrolled to its top does not show until told to.
  local top = boxes["0:true"]
  if top then
    for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
      vim.api.nvim_win_call(win, function()
        local view = vim.fn.winsaveview()
        if view.topline == 1 then
          vim.fn.winrestview({ topfill = #top[3] })
        end
      end)
    end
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
