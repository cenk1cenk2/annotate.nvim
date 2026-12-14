local M = {
  ---@type { win: snacks.win, focused: boolean }?
  hover = nil,
}

local config = require("annotate.config")
local git = require("annotate.git")
local input = require("annotate.input")
local marks = require("annotate.marks")
local sources = require("annotate.sources")
local store = require("annotate.store")

---@param message string
---@param level? integer
local function notify(message, level)
  vim.notify(message, level or vim.log.levels.WARN, { title = config.options.notify.title })
end

---@param bufnr integer
---@param line1 integer
---@param line2 integer
---@return annotate.Location?
local function resolve(bufnr, line1, line2)
  local location = sources.resolve(bufnr, line1, line2)
  if not location then
    notify("No annotation source matches this buffer.")
  end

  return location
end

--- Every annotation covering the cursor line, the whole-file ones only on line 1 when nothing else covers it.
---@return annotate.Annotation[]
local function under_cursor()
  local location = resolve(0, vim.fn.line("."), vim.fn.line("."))
  if not location then
    return {}
  end

  local annotations = vim.tbl_filter(function(annotation)
    return annotation.line > 0 and location.line >= annotation.line and location.line <= (annotation.line_end or annotation.line)
  end, store.for_file(location.file, location.rev))
  if #annotations == 0 and location.line == 1 then
    annotations = vim.tbl_filter(function(annotation)
      return annotation.line == 0
    end, store.for_file(location.file, location.rev))
  end

  if #annotations == 0 then
    notify("No annotation under the cursor.")
  end

  return annotations
end

--- Calls back with the only annotation, or lets the user choose one when they overlap, optionally offering all of them.
---@param annotations annotate.Annotation[]
---@param all boolean
---@param callback fun(chosen: annotate.Annotation[])
local function choose(annotations, all, callback)
  if #annotations == 1 then
    return callback(annotations)
  end

  local items = vim.list_extend({}, annotations)
  if all then
    table.insert(items, "All of them")
  end

  vim.ui.select(items, {
    prompt = config.options.picker.title,
    format_item = function(item)
      if type(item) == "string" then
        return item
      end

      return M.describe(item)
    end,
  }, function(item)
    if item then
      callback(type(item) == "string" and annotations or { item })
    end
  end)
end

---@param location annotate.Location
---@param opts { type?: string, origin?: integer } origin is the annotated buffer, captured when the command runs
local function create(location, opts)
  input.open({ type = opts.type or config.options.default_type or config.options.types[1].key, location = location, origin = opts.origin }, function(type_key, text, reach)
    if not type_key then
      return
    end

    store.add(vim.tbl_extend("force", location, { type = type_key, text = text, reach = reach }))
    marks.refresh()
  end)
end

--- Location of the given line range, the visual selection, or the current line.
---@param opts { line1?: integer, line2?: integer }
---@return annotate.Location?
local function selection(opts)
  local line1, line2 = opts.line1, opts.line2 or opts.line1
  if not line1 then
    if vim.fn.mode():match("^[vV\22]") then
      line1, line2 = vim.fn.line("v"), vim.fn.line(".")
      vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
    else
      line1 = vim.fn.line(".")
      line2 = line1
    end
  end

  return resolve(0, math.min(line1, line2), math.max(line1, line2))
end

--- Lets the user choose an annotation type, calling back with its key unless cancelled.
---@param callback fun(key: string)
local function choose_type(callback)
  local names = vim.tbl_map(function(t)
    return t.name:upper()
  end, config.options.types)
  local width = 0
  for _, name in ipairs(names) do
    width = math.max(width, vim.fn.strdisplaywidth(name))
  end

  require("snacks").picker.pick({
    title = "Annotation type",
    layout = config.options.picker.layout,
    items = vim.tbl_map(function(t)
      local reaches = vim.tbl_map(function(reach)
        return ("[%s]"):format(reach)
      end, t.reaches)
      local prompts = vim.tbl_map(function(reach)
        return ("**[%s]** %s"):format(reach, config.prompt(t, "export", reach))
      end, t.reaches)
      local name = t.name:upper()

      return {
        text = ("%s %s  %s"):format(t.icon, t.name, table.concat(t.reaches, " · ")),
        key = t.key,
        row = {
          { t.icon .. " ", marks.hl(t, "Border") },
          { name .. (" "):rep(width - vim.fn.strdisplaywidth(name) + 1), marks.hl(t, "Title") },
          { table.concat(reaches, " ") .. "  ", "SnacksPickerComment" },
          { vim.split(config.prompt(t, "export", t.reaches[1]), "\n", { plain = true })[1], "SnacksPickerComment" },
        },
        preview = { text = ("## %s %s\n\n%s"):format(t.icon, name, table.concat(prompts, "\n\n")), ft = "markdown" },
      }
    end, config.options.types),
    format = function(item)
      return item.row
    end,
    preview = "preview",
    confirm = function(picker, item)
      picker:close()
      if item then
        callback(item.key)
      end
    end,
  })
end

--- Annotates the current line, the visual selection, or the given line range.
---@param opts? { type?: string, line1?: integer, line2?: integer }
function M.add(opts)
  opts = opts or {}

  local origin = vim.api.nvim_get_current_buf()
  local location = selection(opts)
  if location then
    create(location, vim.tbl_extend("force", opts, { origin = origin }))
  end
end

--- Like `add`, choosing the annotation type before writing the note.
---@param opts? { line1?: integer, line2?: integer }
function M.add_with_type(opts)
  local origin = vim.api.nvim_get_current_buf()
  local location = selection(opts or {})
  if location then
    choose_type(function(key)
      create(location, { type = key, origin = origin })
    end)
  end
end

--- Annotates the current file as a whole.
---@param opts? { type?: string }
function M.add_file(opts)
  local location = resolve(0, 0, 0)
  if location then
    create(location, opts or {})
  end
end

--- Like `add_file`, choosing the annotation type before writing the note.
function M.add_file_with_type()
  local location = resolve(0, 0, 0)
  if location then
    choose_type(function(key)
      create(location, { type = key })
    end)
  end
end

--- Adds a note about the repository as a whole, attached to no file.
---@param opts? { type?: string }
function M.add_repository(opts)
  create({ line = 0 }, opts or {})
end

--- Like `add_repository`, choosing the annotation type before writing the note.
function M.add_repository_with_type()
  choose_type(function(key)
    create({ line = 0 }, { type = key })
  end)
end

--- Edits the annotation under the cursor.
function M.edit()
  local annotations = under_cursor()
  if #annotations == 0 then
    return
  end

  choose(annotations, false, function(chosen)
    local annotation = chosen[1]

    input.open({ type = annotation.type, text = annotation.text, reach = annotation.reach }, function(type_key, text, reach)
      if not type_key then
        return
      end

      store.update(annotation.id, { type = type_key, text = text, reach = reach or vim.NIL })
      marks.refresh()
    end)
  end)
end

---@param prompt string
---@param callback fun()
---@param cancel? fun() called when the answer is not Yes
local function confirm(prompt, callback, cancel)
  vim.ui.select({ "Yes", "No" }, { prompt = prompt }, function(choice)
    if choice == "Yes" then
      callback()
    elseif cancel then
      cancel()
    end
  end)
end

--- Closes the picker while `spawn` shows a window of its own, like the input or a confirmation, so it can take the focus,
--- then reopens it with its query, selection and cursor once `spawn` calls `done`, unless it was told not to.
---@param picker snacks.Picker
---@param spawn fun(done: fun(reopen?: boolean))
local function detach(picker, spawn)
  local source = picker.opts.source
  picker:close()

  spawn(function(reopen)
    if reopen ~= false then
      vim.schedule(function()
        require("snacks").picker.resume({ source = source })
      end)
    end
  end)
end

--- Deletes the annotations, asking first when `confirm_delete` is set and it is not forced.
---@param annotations annotate.Annotation[]
---@param force? boolean
---@param callback fun()
---@param cancel? fun() called when the confirmation is not answered with Yes
local function remove(annotations, force, callback, cancel)
  local function delete()
    for _, annotation in ipairs(annotations) do
      store.delete(annotation.id)
    end
    callback()
  end

  if force or not config.options.confirm_delete then
    return delete()
  end

  confirm(
    #annotations == 1 and ("Delete %s annotation: %s?"):format(marks.type(annotations[1]).name, vim.split(annotations[1].text, "\n", { plain = true })[1])
      or ("Delete %d annotations?"):format(#annotations),
    delete,
    cancel
  )
end

--- Deletes the annotation under the cursor after confirmation, choosing first when several overlap.
---@param opts? { force?: boolean } force skips the confirmation
function M.delete(opts)
  opts = opts or {}

  local annotations = under_cursor()
  if #annotations == 0 then
    return
  end

  choose(annotations, true, function(chosen)
    remove(chosen, opts.force, marks.refresh)
  end)
end

--- Where the annotation was posted as a markdown list followed by a blank line, empty when it never was.
---@param annotation annotate.Annotation
---@return string[]
local function posted(annotation)
  local lines = vim.tbl_map(function(entry)
    return ("- %s"):format(require("annotate.publishers").describe(entry))
  end, annotation.posted or {})
  if #lines > 0 then
    table.insert(lines, "")
  end

  return lines
end

--- Lines a note covers, read from its revision or the working tree, nil for whole-file and repository notes or when they can not be read.
---@param root string
---@param annotation annotate.Annotation
---@return string[]?
local function covered(root, annotation)
  if not annotation.file or annotation.line == 0 then
    return nil
  end

  local lines
  if annotation.rev then
    local object = annotation.rev:sub(-1) == ":" and annotation.rev .. annotation.file or ("%s:%s"):format(annotation.rev, annotation.file)
    local result = vim.system({ "git", "-C", root, "show", object }, { text = true }):wait()
    lines = result.code == 0 and vim.split(result.stdout, "\n", { plain = true }) or nil
  else
    local ok, content = pcall(vim.fn.readfile, vim.fs.joinpath(root, annotation.file))
    lines = ok and content or nil
  end

  return lines and vim.list_slice(lines, annotation.line, annotation.line_end or annotation.line)
end

--- Markdown preview of a note: a heading with its type, reach and age, where it was posted, the code it covers in a fenced block
--- opening with a comment on its location when it covers lines, the location above the block when the language has no comments, then its text.
---@param root string
---@param annotation annotate.Annotation
---@return string
function M.preview_note(root, annotation)
  local t = marks.type(annotation)
  local lines = { ("## %s %s · [%s] · %s"):format(t.icon, t.name:upper(), marks.reach(annotation), M.age(annotation.created_at)), "" }
  vim.list_extend(lines, posted(annotation))

  local code = covered(root, annotation)
  if code then
    local fence = "```"
    while vim.iter(code):any(function(line)
      return line:find(fence, 1, true) ~= nil
    end) do
      fence = fence .. "`"
    end

    local location = require("annotate.export").location(annotation)
    local ft = vim.filetype.match({ filename = annotation.file })
    local commentstring = ft and vim.filetype.get_option(ft, "commentstring") or ""
    local comment = commentstring:find("%s", 1, true) and commentstring:gsub("%%s", function()
      return location
    end)
    if not comment then
      vim.list_extend(lines, { ("`%s`"):format(location), "" })
    end

    table.insert(lines, fence .. (ft or ""))
    if comment then
      table.insert(lines, comment)
    end
    vim.list_extend(lines, code)
    vim.list_extend(lines, { fence, "" })
  end

  table.insert(lines, annotation.text)

  return table.concat(lines, "\n")
end

--- Shows the annotations on the cursor line in a float, focusing the float when it is already open.
function M.show()
  local cfg = config.options.show

  if M.hover and M.hover.win:valid() and cfg.focusable then
    M.hover.focused = true

    return M.hover.win:focus()
  end

  local annotations = under_cursor()
  if #annotations == 0 then
    return
  end

  local lines = {}
  for index, annotation in ipairs(annotations) do
    local t = marks.type(annotation)
    local reach = marks.reach(annotation)
    local prompt = config.prompt(t, "export", reach)

    if index > 1 then
      vim.list_extend(lines, { "", "---", "" })
    end
    vim.list_extend(lines, {
      ("## %s %s · [%s] · %s"):format(t.icon, t.name:upper(), reach, M.age(annotation.created_at)),
      "",
      ("`%s`"):format(require("annotate.export").location(annotation)),
      "",
    })
    vim.list_extend(lines, posted(annotation))
    if prompt ~= "" then
      vim.list_extend(lines, { ("_%s_"):format(prompt), "" })
    end
    vim.list_extend(lines, vim.split(annotation.text, "\n", { plain = true }))
  end

  local border = cfg.border or config.options.input.border
  local kinds = vim.fn.uniq(vim.fn.sort(vim.tbl_map(function(annotation)
    return annotation.type
  end, annotations)))
  local t = #kinds == 1 and marks.type(annotations[1]) or nil

  local ok, snacks = pcall(require, "snacks")
  if not ok then
    local bufnr, win = vim.lsp.util.open_floating_preview(lines, "markdown", {
      border = border,
      max_width = cfg.max_width,
      max_height = cfg.max_height,
      focusable = cfg.focusable,
      focus_id = "annotate",
    })
    if t then
      input.border(win, t)
    end

    return bufnr, win
  end

  local width = 1
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(width, cfg.max_width)

  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
  end

  local hover = { focused = false }
  hover.win = snacks.win({
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = math.min(height, cfg.max_height),
    border = border,
    focusable = cfg.focusable,
    enter = false,
    text = lines,
    bo = { filetype = "markdown", modifiable = false },
    wo = { wrap = true, linebreak = true },
    keys = { q = { "q", "close", desc = "Close" }, ["<Esc>"] = { "<Esc>", "close", desc = "Close" } },
    footer_keys = { "q" },
    on_buf = function(self)
      pcall(vim.treesitter.start, self.buf, "markdown")
    end,
  })
  hover.win:on({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, function(self)
    if not hover.focused then
      self:close()
    end
  end, { buffer = vim.api.nvim_get_current_buf() })
  hover.win:on("WinLeave", function(self)
    self:close()
  end, { buf = true })
  if t and hover.win:valid() then
    input.border(hover.win.win, t)
  end
  M.hover = hover
end

---@param forward boolean
local function jump(forward)
  local bufnr = vim.api.nvim_get_current_buf()
  local rows = vim.tbl_map(function(mark)
    return mark[2] + 1
  end, vim.api.nvim_buf_get_extmarks(bufnr, marks.ns, 0, -1, {}))
  rows = vim.fn.uniq(vim.fn.sort(rows, "n"))

  if #rows == 0 then
    return notify("No annotations in this buffer.", vim.log.levels.INFO)
  end

  local current = vim.fn.line(".")
  local target = forward and rows[1] or rows[#rows]
  for i = 1, #rows do
    local row = forward and rows[i] or rows[#rows - i + 1]
    if forward and row > current or not forward and row < current then
      target = row
      break
    end
  end

  vim.api.nvim_win_set_cursor(0, { target, 0 })
end

function M.next()
  jump(true)
end

function M.prev()
  jump(false)
end

--- Where an annotation was posted, like `draft !5, published #1`, nil when it never was.
---@param annotation annotate.Annotation
---@return string?
function M.status(annotation)
  if not annotation.posted or #annotation.posted == 0 then
    return nil
  end

  return table.concat(
    vim.tbl_map(function(entry)
      return ("%s %s"):format(entry.state, entry.reference)
    end, annotation.posted),
    ", "
  )
end

--- How long ago a time was in its largest whole unit, like `3d`.
---@param time integer
---@return string
function M.age(time)
  local seconds = os.time() - time
  for _, unit in ipairs({ { 31536000, "y" }, { 2592000, "mo" }, { 604800, "w" }, { 86400, "d" }, { 3600, "h" }, { 60, "m" } }) do
    if seconds >= unit[1] then
      return ("%d%s"):format(math.floor(seconds / unit[1]), unit[2])
    end
  end

  return "now"
end

--- Whether a note on the working tree covers lines past the end of its file, counting the lines of each file once in `counts`.
---@param root string
---@param annotation annotate.Annotation
---@param counts table<string, integer>
---@return boolean
function M.stale(root, annotation, counts)
  if not annotation.file or annotation.rev or annotation.line == 0 then
    return false
  end

  local path = vim.fs.joinpath(root, annotation.file)
  counts[path] = counts[path] or (vim.uv.fs_stat(path) and #vim.fn.readfile(path) or 0)

  return (annotation.line_end or annotation.line) > counts[path]
end

--- Display width of the widest of the strings.
---@param list string[]
---@return integer
local function widest(list)
  local width = 0
  for _, s in ipairs(list) do
    width = math.max(width, vim.fn.strdisplaywidth(s))
  end

  return width
end

--- Text of highlighted chunks, leaving out the extmarks among them.
---@param chunks snacks.picker.Highlight[]
---@return string
local function flat(chunks)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1] or ""
  end, chunks))
end

--- Chunks of the location of an annotation: the directory dimmed, then the file and its lines, a revision shortened.
---@param annotation annotate.Annotation
---@return snacks.picker.Highlight[]
local function location_chunks(annotation)
  if not annotation.file then
    return { { config.options.export.repository, "SnacksPickerDir" } }
  end

  local dir = vim.fs.dirname(annotation.file)
  local chunks = {
    { dir ~= "." and dir .. "/" or "", "SnacksPickerDir" },
    { vim.fs.basename(annotation.file), "SnacksPickerFile" },
  }
  if annotation.line > 0 then
    local lines = annotation.line_end and ("%d-%d"):format(annotation.line, annotation.line_end) or tostring(annotation.line)
    table.insert(chunks, { (annotation.rev and ":~%s" or ":%s"):format(lines), "SnacksPickerRow" })
  end
  if annotation.rev then
    table.insert(chunks, { (" @%s"):format(annotation.rev:sub(1, 7)), "SnacksPickerComment" })
  end

  return chunks
end

--- Picker row of an annotation as highlighted chunks: its type and reach padded to the widest configured ones, its location
--- padded to `width`, its first line, then at the right edge the branch it comes from, a mark when it went stale, and its age.
---@param annotation annotate.Annotation
---@param opts? { width?: integer, branch?: string, stale?: boolean }
---@return snacks.picker.Highlight[]
function M.row(annotation, opts)
  opts = opts or {}
  local t = marks.type(annotation)
  local names, reaches = {}, {}
  for _, configured in ipairs(config.options.types) do
    table.insert(names, configured.name:upper())
    for _, reach in ipairs(configured.reaches) do
      table.insert(reaches, ("[%s]"):format(reach))
    end
  end

  local name = t.name:upper()
  local reach = ("[%s]"):format(marks.reach(annotation))
  local chunks = {
    { t.icon .. " ", marks.hl(t, "Border") },
    { name .. (" "):rep(widest(names) - vim.fn.strdisplaywidth(name) + 1), marks.hl(t, "Title") },
    { reach .. (" "):rep(widest(reaches) - vim.fn.strdisplaywidth(reach) + 2), "SnacksPickerComment" },
  }

  local location = location_chunks(annotation)
  vim.list_extend(chunks, location)
  local used = vim.fn.strdisplaywidth(flat(location))
  table.insert(chunks, { (" "):rep(math.max(opts.width or 0, used) - used + 2) })
  table.insert(chunks, { vim.split(annotation.text, "\n", { plain = true })[1] })

  local edge = {}
  if opts.branch then
    vim.list_extend(edge, { { ("[%s]"):format(opts.branch), "SnacksPickerSpecial" }, { " " } })
  end
  if opts.stale then
    vim.list_extend(edge, { { "⚠", "DiagnosticWarn" }, { " " } })
  end
  table.insert(edge, { M.age(annotation.created_at), "SnacksPickerComment" })
  table.insert(chunks, { col = 0, virt_text = edge, virt_text_pos = "right_align", hl_mode = "combine" })

  return chunks
end

--- Picker row of an annotation as plain text: its type, reach, location and first line.
---@param annotation annotate.Annotation
---@return string
function M.describe(annotation)
  return (flat(M.row(annotation)):gsub("%s+$", ""))
end

--- Snacks picker windows binding the keys of the named `M.actions`, leaving out the disabled ones,
--- the input listing those of `picker.hints` in its footer, and the actions they run.
---@param names string[]
---@return table<string, table>, table<string, table>
local function bind(names)
  local actions = {}
  local keys = {}
  local hints = {}
  for _, name in ipairs(names) do
    local key = config.options.picker.keys[name]
    if key then
      actions["annotate_" .. name] = M.actions[name]
      keys[key] = { "annotate_" .. name, mode = { "i", "n" }, desc = M.actions[name].desc }
      if vim.list_contains(config.options.picker.hints, name) then
        table.insert(hints, key)
      end
    end
  end

  return {
    input = { keys = keys, footer_keys = #hints > 0 and hints or nil },
    list = { keys = keys },
  }, actions
end

---@alias annotate.Scope "all"|"buffer"|"file"|"lines"|"cursor"|"repository"

--- Scopes of the picker in the order its keys cycle through them.
---@type annotate.Scope[]
M.scopes = { "all", "buffer", "file", "lines", "cursor", "repository" }

--- Whether an annotation is in a scope of the picker. `buffer`, `file` and `lines` take the notes on the file of the buffer
--- the picker was opened on at any revision, `cursor` those covering its cursor line at its revision, with the whole-file ones on line 1.
---@param scope annotate.Scope
---@param annotation annotate.Annotation
---@param here { file?: annotate.Location, cursor?: annotate.Location }
---@return boolean
local function within(scope, annotation, here)
  if scope == "all" then
    return true
  elseif scope == "repository" then
    return annotation.file == nil
  elseif scope == "cursor" then
    local location = here.cursor

    return location ~= nil
      and annotation.file == location.file
      and annotation.rev == location.rev
      and (annotation.line == 0 and location.line == 1 or annotation.line > 0 and location.line >= annotation.line and location.line <= (annotation.line_end or annotation.line))
  end

  local inside = here.file ~= nil and annotation.file == here.file.file
  if scope == "file" then
    return inside and annotation.line == 0
  elseif scope == "lines" then
    return inside and annotation.line > 0
  end

  return inside
end

--- Annotations to pick from in the scope: those of the current branch, then with `all` those of the other branches carrying their branch.
---@param all? boolean
---@param keep fun(annotation: annotate.Annotation): boolean
---@return { annotation: annotate.Annotation, branch?: string }[]
local function candidates(all, keep)
  local list = vim.tbl_map(function(annotation)
    return { annotation = annotation }
  end, vim.tbl_filter(keep, store.all()))

  if all then
    for _, entry in ipairs(store.branches()) do
      for _, annotation in ipairs(vim.tbl_filter(keep, entry.annotations)) do
        table.insert(list, { annotation = annotation, branch = entry.branch or "repository" })
      end
    end
  end

  return list
end

--- Copies notes of other branches into the store of the current branch, returning the notes of the store they became.
---@param list { annotation: annotate.Annotation, branch?: string }[]
---@return annotate.Annotation[]
local function bring(list)
  local copies = {}
  for _, candidate in ipairs(list) do
    if candidate.branch then
      local copy = vim.deepcopy(candidate.annotation)
      copy.posted = nil
      table.insert(copies, copy)
    end
  end
  if #copies == 0 then
    return {}
  end

  local count = store.merge(copies)
  marks.refresh()
  notify(("Restored %d annotations into %s."):format(count, store.branch or "the repository"), vim.log.levels.INFO)

  return vim.tbl_map(store.same, copies)
end

--- Window of the current tabpage showing the file of an annotation at its revision, with `loose` at any revision when none does.
---@param annotation annotate.Annotation
---@param loose? boolean
---@return integer?
function M.window(annotation, loose)
  local fallback
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local location = vim.api.nvim_win_get_config(win).relative == "" and sources.resolve(vim.api.nvim_win_get_buf(win), 1, 1)
    if location and location.file == annotation.file then
      if location.rev == annotation.rev then
        return win
      end
      fallback = fallback or win
    end
  end

  return loose and fallback or nil
end

--- Picks an annotation of the repository and jumps to it.
--- `all` also lists the notes of the other branches with `store.per_branch`; choosing one copies it into the current branch first.
--- `scope` is the scope the picker opens on, `all` by default, and its keys switch between `M.scopes`.
---@param opts? { all?: boolean, scope?: annotate.Scope }
function M.pick(opts)
  opts = opts or {}
  local r = git.workspace()
  local scope = opts.scope or "all"
  if not vim.list_contains(M.scopes, scope) then
    error(("annotate: unknown picker scope: %s"):format(scope))
  end

  local line = vim.fn.line(".")
  local here = { file = sources.resolve(0, 0, 0), cursor = sources.resolve(0, line, line) }
  if scope ~= "all" and scope ~= "repository" and not here.file then
    return notify("No annotation source matches this buffer.")
  end

  if #candidates(opts.all, function()
    return true
  end) == 0 then
    return notify("There are no annotations.", vim.log.levels.INFO)
  end

  local function open(candidate)
    local annotation = candidate.branch and bring({ candidate })[1] or candidate.annotation
    if not annotation.file then
      return input.open({ type = annotation.type, text = annotation.text, reach = annotation.reach }, function(type_key, text, reach)
        if type_key then
          store.update(annotation.id, { type = type_key, text = text, reach = reach or vim.NIL })
        end
      end)
    end

    local function land(win)
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { math.min(math.max(annotation.line, 1), vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))), 0 })
    end

    local shown = M.window(annotation)
    if shown then
      return land(shown)
    end

    if require("annotate.sources.diffview").show(annotation.file, function()
      land(M.window(annotation, true) or vim.api.nvim_get_current_win())
    end) then
      return
    end

    vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(r, annotation.file)))
    land(vim.api.nvim_get_current_win())
    if annotation.rev then
      notify(("This note was taken on %s; the lines may have moved in the working tree."):format(annotation.rev), vim.log.levels.INFO)
    end
  end

  local win, actions = bind(vim.list_extend({ "scope_next", "scope_prev", "describe" }, opts.all and { "restore" } or { "edit", "delete", "delete_all", "type", "split" }))

  local function listed(picker_opts)
    local list = candidates(picker_opts.branches, function(annotation)
      return within(picker_opts.scope, annotation, here)
    end)
    table.sort(list, function(a, b)
      return require("annotate.export").compare(a.annotation, b.annotation)
    end)

    return list
  end

  require("snacks").picker.pick({
    source = "annotate",
    title = M.title(scope, opts.all, listed({ scope = scope, branches = opts.all })),
    scope = scope,
    branches = opts.all,
    listed = listed,
    layout = config.options.picker.layout,
    sort = { fields = { "score:desc", "idx" } },
    finder = function(picker_opts)
      local list = listed(picker_opts)
      local width = widest(vim.tbl_map(function(candidate)
        return flat(location_chunks(candidate.annotation))
      end, list))
      local counts = {}

      return vim.tbl_map(function(candidate)
        local annotation = candidate.annotation
        return {
          text = table.concat({ M.describe(annotation), candidate.branch and ("[%s]"):format(candidate.branch) or "", (annotation.text:gsub("\n", " ")) }, " "),
          row = M.row(annotation, { width = width, branch = candidate.branch, stale = M.stale(r, annotation, counts) }),
          file = annotation.file and vim.fs.joinpath(r, annotation.file),
          pos = annotation.file and { math.max(annotation.line, 1), 0 },
          annotation = annotation,
          candidate = candidate,
        }
      end, list)
    end,
    actions = actions,
    win = win,
    format = function(item)
      return item.row
    end,
    preview = function(ctx)
      local annotation = ctx.item.annotation
      if ctx.picker.opts.describe then
        ctx.item.preview = { text = table.concat(input.describe(marks.type(annotation), marks.reach(annotation)), "\n"), ft = "markdown" }

        return require("snacks").picker.preview.preview(ctx)
      elseif annotation.file and annotation.line == 0 then
        return require("snacks").picker.preview.file(ctx)
      end

      ctx.item.note = ctx.item.note or M.preview_note(r, annotation)
      ctx.item.preview = { text = ctx.item.note, ft = "markdown" }

      return require("snacks").picker.preview.preview(ctx)
    end,
    confirm = function(picker, item)
      picker:close()
      if item then
        open(item.candidate)
      end
    end,
  })
end

--- Title of the picker, naming its scope unless it lists every note, followed by the icon and count of each type listed.
---@param scope annotate.Scope
---@param all? boolean whether it lists the notes of the other branches
---@param list? { annotation: annotate.Annotation }[]
---@return string
function M.title(scope, all, list)
  local counts = {}
  for _, candidate in ipairs(list or {}) do
    counts[candidate.annotation.type] = (counts[candidate.annotation.type] or 0) + 1
  end

  local types = {}
  for _, t in ipairs(config.options.types) do
    if counts[t.key] then
      table.insert(types, ("%s %d"):format(t.icon, counts[t.key]))
    end
  end

  return ("%s%s%s%s"):format(
    config.options.picker.title,
    scope ~= "all" and (" (%s)"):format(scope) or "",
    all and " (all branches)" or "",
    #types > 0 and " · " .. table.concat(types, "  ") or ""
  )
end

--- Moves the picker by `step` through `M.scopes`.
---@param picker snacks.Picker
---@param step integer
local function rescope(picker, step)
  picker.opts.scope = M.scopes[(vim.fn.index(M.scopes, picker.opts.scope) + step) % #M.scopes + 1]
  picker.title = M.title(picker.opts.scope, picker.opts.branches, picker.opts.listed(picker.opts))
  picker:refresh()
end

--- Picker actions on the selected annotations, in the shape snacks.nvim takes them.
---@type table<string, { desc: string, action: fun(picker: snacks.Picker, item?: snacks.picker.Item) }>
M.actions = {
  scope_next = {
    desc = "Next scope",
    action = function(picker)
      rescope(picker, 1)
    end,
  },
  scope_prev = {
    desc = "Previous scope",
    action = function(picker)
      rescope(picker, -1)
    end,
  },
  describe = {
    desc = "Describe type",
    action = function(picker)
      picker.opts.describe = not picker.opts.describe
      picker.preview:show(picker, { force = true })
    end,
  },
  edit = {
    desc = "Edit",
    action = function(picker, item)
      if not item then
        return
      end

      detach(picker, function(done)
        input.open({ type = item.annotation.type, text = item.annotation.text, reach = item.annotation.reach }, function(type_key, text, reach)
          if type_key then
            store.update(item.annotation.id, { type = type_key, text = text, reach = reach or vim.NIL })
            marks.refresh()
          end
          done()
        end)
      end)
    end,
  },
  delete = {
    desc = "Delete",
    action = function(picker)
      local annotations = vim.tbl_map(function(item)
        return item.annotation
      end, picker:selected({ fallback = true }))
      if #annotations == 0 then
        return
      end

      if config.options.picker.force.delete or not config.options.confirm_delete then
        return remove(annotations, true, function()
          marks.refresh()
          picker:refresh()
        end)
      end

      detach(picker, function(done)
        remove(annotations, false, function()
          marks.refresh()
          done()
        end, done)
      end)
    end,
  },
  delete_all = {
    desc = "Archive and clear all annotations",
    action = function(picker)
      local function clear()
        picker:close()
        M.clear({ force = true })
      end

      if config.options.picker.force.delete_all then
        return clear()
      end

      detach(picker, function(done)
        confirm("Archive and clear all annotations?", function()
          clear()
          done(false)
        end, done)
      end)
    end,
  },
  split = {
    desc = "Archive all annotations and keep the selected ones",
    action = function(picker)
      local annotations = vim.tbl_map(function(item)
        return item.annotation
      end, picker:selected({ fallback = true }))
      if #annotations == 0 then
        return
      end

      local total = #store.all()
      local function split()
        picker:close()
        store.split(annotations)
        marks.refresh()

        notify(("Kept %d notes, archived %d."):format(#annotations, total), vim.log.levels.INFO)
      end

      if config.options.picker.force.split then
        return split()
      end

      detach(picker, function(done)
        confirm(("Archive all %d annotations and keep the %d selected?"):format(total, #annotations), function()
          split()
          done(false)
        end, done)
      end)
    end,
  },
  restore = {
    desc = "Bring to branch",
    action = function(picker)
      bring(vim.tbl_map(function(item)
        return item.candidate
      end, picker:selected({ fallback = true })))
      picker:refresh()
    end,
  },
  restore_delete = {
    desc = "Delete archives",
    action = function(picker)
      local paths = vim.tbl_map(function(item)
        return item.path
      end, picker:selected({ fallback = true }))
      if #paths == 0 then
        return
      end

      if config.options.picker.force.delete then
        store.remove_archives(paths)
        return picker:refresh()
      end

      detach(picker, function(done)
        confirm(("Delete %d archives permanently?"):format(#paths), function()
          store.remove_archives(paths)
          done()
        end, done)
      end)
    end,
  },
  restore_clear = {
    desc = "Delete every archive permanently",
    action = function(picker)
      local function clear()
        picker:close()
        M.clear_archive({ force = true })
      end

      if config.options.picker.force.restore_clear then
        return clear()
      end

      detach(picker, function(done)
        confirm("Delete every archive of this repository permanently?", function()
          clear()
          done(false)
        end, done)
      end)
    end,
  },
  type = {
    desc = "Cycle annotation type",
    action = function(picker)
      local types = config.options.types

      for _, item in ipairs(picker:selected({ fallback = true })) do
        local _, index = config.type(item.annotation.type)
        local t = types[(index or 0) % #types + 1]
        local reach = item.annotation.reach
        store.update(item.annotation.id, { type = t.key, reach = vim.list_contains(t.reaches, reach) and reach ~= t.reaches[1] and reach or vim.NIL })
      end

      marks.refresh()
      picker:refresh()
    end,
  },
}

--- Describes an archive by its time, its branch when it was the store of one, its note count and its notes per type.
---@param path string
---@return string
local function archive_label(path)
  local content = store.decode(path)
  local annotations = content.annotations or {}

  local counts = {}
  for _, annotation in ipairs(annotations) do
    counts[annotation.type] = (counts[annotation.type] or 0) + 1
  end

  local types, icons = {}, {}
  for _, t in ipairs(config.options.types) do
    if counts[t.key] then
      table.insert(types, ("%d %s"):format(counts[t.key], t.key))
      vim.list_extend(icons, { { ("%s %d"):format(t.icon, counts[t.key]), marks.hl(t, "Title") }, { "  " } })
      counts[t.key] = nil
    end
  end
  for key, count in vim.spairs(counts) do
    table.insert(types, ("%d %s"):format(count, key))
    vim.list_extend(icons, { { ("? %d"):format(count), "SnacksPickerComment" }, { "  " } })
  end

  local year, month, day, hour, min = vim.fs.basename(path):match("%-(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)%d%d[%-%d]*%.json$")
  local date = ("%s-%s-%s %s:%s"):format(year, month, day, hour, min)
  local row = {
    { date .. "  ", "SnacksPickerBold" },
    { ("%3d notes  "):format(#annotations), "SnacksPickerComment" },
  }
  vim.list_extend(row, icons)
  if content.branch then
    table.insert(row, { col = 0, virt_text = { { ("[%s]"):format(content.branch), "SnacksPickerSpecial" } }, virt_text_pos = "right_align", hl_mode = "combine" })
  end

  return ("%s%s · %d notes · %s"):format(date, content.branch and (" · " .. content.branch) or "", #annotations, table.concat(types, ", ")), row
end

--- Restores an archive, archiving the current notes first unless merging into them.
---@param path string
---@param mode? "merge"|"replace"
local function restore(path, mode)
  local count = store.restore(path, mode or "replace")
  marks.refresh()

  notify(("Restored %d annotations from %s."):format(count, path), vim.log.levels.INFO)
end

--- Picks an archive of the repository and restores it.
---@param opts? { mode?: "merge"|"replace" } `merge` appends the archive to the current notes instead of archiving them first
function M.restore(opts)
  opts = opts or {}
  if #store.archives() == 0 then
    return notify("There are no archives.", vim.log.levels.INFO)
  end

  local win, actions = bind({ "restore_delete", "restore_clear" })

  require("snacks").picker.pick({
    source = "annotate_archive",
    title = "Restore archive",
    layout = config.options.picker.layout,
    finder = function()
      return vim.tbl_map(function(path)
        local label, row = archive_label(path)
        return {
          text = label,
          row = row,
          path = path,
          preview = { text = require("annotate.export").render(store.read(path)), ft = "markdown" },
        }
      end, store.archives())
    end,
    actions = actions,
    win = win,
    format = function(item)
      return item.row
    end,
    preview = "preview",
    confirm = function(picker, item)
      picker:close()
      if item then
        restore(item.path, opts.mode)
      end
    end,
  })
end

--- Permanently deletes every archive of the repository after confirmation.
---@param opts? { force?: boolean } force skips the confirmation
function M.clear_archive(opts)
  local function clear()
    local archives = store.archives()
    store.remove_archives(archives)

    notify(("Deleted %d archives."):format(#archives), vim.log.levels.INFO)
  end

  if (opts or {}).force then
    return clear()
  end

  confirm("Delete every archive of this repository permanently?", clear)
end

--- Sends the annotations of the repository to the quickfix list.
function M.quickfix()
  local r = git.workspace()

  vim.fn.setqflist({}, " ", {
    title = config.options.quickfix.title,
    items = vim.tbl_map(function(annotation)
      local t = marks.type(annotation)
      local status = M.status(annotation)

      return {
        filename = annotation.file and vim.fs.joinpath(r, annotation.file),
        lnum = annotation.file and math.max(annotation.line, 1) or 0,
        end_lnum = annotation.line_end,
        valid = annotation.file and 1 or 0,
        type = t.name:sub(1, 1):upper(),
        text = ("[%s]%s %s  %s%s"):format(
          t.name:upper(),
          annotation.reach and (" (%s)"):format(annotation.reach) or "",
          require("annotate.export").location(annotation),
          vim.split(annotation.text, "\n", { plain = true })[1],
          status and ("  (%s)"):format(status) or ""
        ),
        user_data = { id = annotation.id, type = annotation.type, reach = marks.reach(annotation), posted = status },
      }
    end, store.all()),
  })

  if config.options.quickfix.open then
    vim.cmd.copen()
  end
end

--- Number of annotations of the repository and its branch, cheap enough to call from a statusline.
---@return integer
function M.count()
  return #store.all()
end

--- Archives the annotations of the repository and clears the marks after confirmation.
---@param opts? { force?: boolean } force skips the confirmation
function M.clear(opts)
  local function clear()
    local archived = store.archive()
    marks.clear()

    notify(archived and ("Archived annotations to %s."):format(archived) or "There were no annotations to archive.", vim.log.levels.INFO)
  end

  if (opts or {}).force then
    return clear()
  end

  confirm("Archive and clear all annotations?", clear)
end

return M
