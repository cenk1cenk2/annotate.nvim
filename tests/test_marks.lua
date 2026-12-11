local H = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local marks = require("annotate.marks")
local store = require("annotate.store")

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("annotate").setup()
      H.repo({ ["a.lua"] = { "one", "two", "three", "four", "five" } })
      vim.cmd.edit("a.lua")
    end,
    post_case = function()
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

T["draws the note in a box below its last line"] = function()
  store.add({ file = "a.lua", line = 2, line_end = 4, type = "report", text = "broken\nmore" })
  marks.render(0)

  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(#extmarks, 1)
  eq(extmarks[1][4].virt_text, nil)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(#boxes, 1)
  eq(boxes[1][2], 3)
  eq(boxes[1][4].virt_lines_above, false)

  local lines = vim.tbl_map(function(line)
    return table.concat(vim.tbl_map(function(chunk)
      return chunk[1]
    end, line))
  end, boxes[1][4].virt_lines)
  eq(#lines, 4)
  eq(lines[1]:find("REPORT · [here] · 2-4", 1, true) ~= nil, true)
  eq(vim.startswith(lines[2], "│ broken"), true)
  eq(vim.startswith(lines[3], "│ more"), true)
  eq(vim.startswith(lines[1], "┌─ "), true)
  eq(vim.startswith(lines[4], "└"), true)
  eq(vim.fn.strdisplaywidth(lines[1]), vim.fn.strdisplaywidth(lines[2]))
  eq(vim.fn.strdisplaywidth(lines[4]), vim.fn.strdisplaywidth(lines[2]))
end

T["puts the box above the first line with position above"] = function()
  require("annotate").setup({ marks = { box = { position = "above" } } })
  store.add({ file = "a.lua", line = 2, line_end = 4, type = "report", text = "broken" })
  store.add({ file = "a.lua", line = 1, type = "report", text = "top" })
  marks.render(0)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(#boxes, 2)
  eq({ boxes[1][2], boxes[1][4].virt_lines_above }, { 0, false })
  eq({ boxes[2][2], boxes[2][4].virt_lines_above }, { 1, true })
end

T["draws a whole-file note in a double-lined box above the first line and scrolls it into view"] = function()
  store.add({ file = "a.lua", line = 0, type = "report", text = "everything" })
  marks.render(0)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(boxes[1][2], 0)
  eq(boxes[1][4].virt_lines_above, true)
  local lines = boxes[1][4].virt_lines
  eq(lines[1][2][1], "╔═ ")
  eq(lines[1][3][1]:find("whole file", 1, true) ~= nil, true)
  eq(vim.startswith(lines[#lines][2][1], "╚"), true)
  eq(vim.fn.winsaveview().topfill, #lines)
end

T["leaves the view alone when the window is scrolled past the first line"] = function()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(string.rep("x\n", 200), "\n"))
  vim.cmd("normal! 100Gzt")
  store.add({ file = "a.lua", line = 0, type = "report", text = "everything" })
  marks.render(0)

  eq(vim.fn.winsaveview().topline, 100)
  eq(vim.fn.winsaveview().topfill, 0)
end

T["stacks the boxes of notes ending on the same line"] = function()
  store.add({ file = "a.lua", line = 2, type = "report", text = "one" })
  store.add({ file = "a.lua", line = 1, line_end = 2, type = "consider", text = "two" })
  marks.render(0)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(#boxes, 1)
  eq(#boxes[1][4].virt_lines, 6)
end

T["indents the box to the first line of the note"] = function()
  vim.api.nvim_buf_set_lines(0, 1, 2, false, { "    two" })
  store.add({ file = "a.lua", line = 2, type = "report", text = "x" })
  marks.render(0)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(boxes[1][4].virt_lines[1][1][1], "    ")
end

T["wraps the text of the box to the window"] = function()
  vim.cmd("vsplit | vertical resize 50")
  store.add({ file = "a.lua", line = 2, type = "report", text = string.rep("word ", 30) })
  marks.render(0)

  local boxes = vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })
  eq(#boxes[1][4].virt_lines > 3, true)
  for _, line in ipairs(boxes[1][4].virt_lines) do
    local width = 0
    for _, chunk in ipairs(line) do
      width = width + vim.fn.strdisplaywidth(chunk[1])
    end
    eq(width < 50, true)
  end
end

T["fills the badge with the type color on a transparent background"] = function()
  vim.api.nvim_set_hl(0, "Normal", {})
  vim.api.nvim_set_hl(0, "AnnotateTestFg", { fg = 0x123456 })
  require("annotate").setup({ types = { { key = "test", name = "Test", icon = "t", hl = "AnnotateTestFg", export = { prompt = "" } } } })
  vim.api.nvim_set_hl(0, "AnnotateTestBadge", {})
  marks.highlights()

  local badge = vim.api.nvim_get_hl(0, { name = "AnnotateTestBadge" })
  eq({ badge.bg, badge.bold }, { 0x123456, true })
  eq(badge.fg ~= nil, true)
end

T["maps a line to the line it lines up with on the other side of a diff"] = function()
  -- a: x D y, b: x y N
  local hunks = { { 2, 1, 1, 0 }, { 3, 0, 3, 1 } }
  eq(marks.counterpart(hunks, 0), 0)
  eq(marks.counterpart(hunks, 1), 1)
  eq(marks.counterpart(hunks, 2), 1)
  eq(marks.counterpart(hunks, 3), 2)

  -- a: x y, b: N x y
  eq(marks.counterpart({ { 0, 0, 1, 1 } }, 1), 2)
  -- a: x C y, b: x C1 C2 y
  eq(marks.counterpart({ { 2, 1, 2, 2 } }, 2), 3)
  eq(marks.counterpart({ { 2, 1, 2, 2 } }, 3), 4)
end

T["pads the other side of a diff so the box keeps the sides in line"] = function()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three", "four", "five" })
  vim.cmd("diffthis")
  local left = vim.api.nvim_get_current_win()
  vim.cmd("rightbelow vnew")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "inserted", "two", "three", "four", "five" })
  vim.cmd("diffthis")
  local right = vim.api.nvim_get_current_win()
  local other = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_current_win(left)

  store.add({ file = "a.lua", line = 2, line_end = 3, type = "report", text = "broken\nmore" })
  marks.render(0)

  local strips = vim.api.nvim_buf_get_extmarks(other, marks.strip_ns, 0, -1, { details = true })
  eq(#strips, 1)
  eq(strips[1][2], 3)
  eq(#strips[1][4].virt_lines, #vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, { details = true })[1][4].virt_lines)

  vim.cmd("redraw")
  eq(vim.fn.screenpos(left, 5, 1).row, vim.fn.screenpos(right, 6, 1).row)
end

T["keeps the summary in diff view buffers with diff off"] = function()
  require("annotate").setup({ marks = { box = { diff = false } } })
  local root = vim.uv.cwd()
  vim.cmd.enew()
  vim.api.nvim_buf_set_name(0, ("diffview://%s/.git/abcdef12345/a.lua"):format(root))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
  store.add({ file = "a.lua", line = 2, type = "report", rev = "abcdef12345", text = "old" })
  marks.render(0)

  eq(#vim.api.nvim_buf_get_extmarks(0, marks.box_ns, 0, -1, {}), 0)
  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(extmarks[1][4].virt_text[1][1]:find("[REPORT](here): old", 1, true) ~= nil, true)
end

T["without boxes"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("annotate").setup({ marks = { box = { enabled = false } } })
    end,
  },
})

T["without boxes"]["renders a sign and virtual text"] = function()
  store.add({ file = "a.lua", line = 2, type = "report", text = "broken\nmore" })
  marks.render(0)

  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(#extmarks, 1)
  eq(extmarks[1][2], 1)
  eq(extmarks[1][4].virt_text[1][1]:find("[REPORT](here): broken", 1, true) ~= nil, true)
end

T["without boxes"]["shows the reach of the note in the virtual text"] = function()
  store.add({ file = "a.lua", line = 2, type = "apply", reach = "pattern", text = "everywhere" })
  marks.render(0)

  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(extmarks[1][4].virt_text[1][1]:find("[APPLY](pattern): everywhere", 1, true) ~= nil, true)
end

T["without boxes"]["leads the virtual text of a range with its lines"] = function()
  store.add({ file = "a.lua", line = 2, line_end = 4, type = "report", text = "broken" })
  marks.render(0)

  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(vim.startswith(extmarks[1][4].virt_text[1][1], "2-4  "), true)
end

T["without boxes"]["shows a whole-file note above the first line led by file"] = function()
  store.add({ file = "a.lua", line = 0, type = "report", text = "everything" })
  marks.render(0)

  local extmarks = vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, { details = true })
  eq(extmarks[1][4].virt_lines_above, true)
  eq(vim.startswith(extmarks[1][4].virt_lines[1][1][1], "file  "), true)
end

T["writes moved lines back to the store on write"] = function()
  local single = store.add({ file = "a.lua", line = 2, type = "report", text = "single" })
  local range = store.add({ file = "a.lua", line = 3, line_end = 4, type = "consider", text = "range" })
  marks.render(0)

  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "new 1", "new 2", "new 3" })
  vim.cmd("silent write")

  store.load(true)
  eq(store.get(single.id).line, 5)
  eq(store.get(range.id).line, 6)
  eq(store.get(range.id).line_end, 7)
end

T["skips annotations past the end of the buffer"] = function()
  store.add({ file = "a.lua", line = 40, type = "report", text = "gone" })
  marks.render(0)

  eq(#vim.api.nvim_buf_get_extmarks(0, marks.ns, 0, -1, {}), 0)
end

return T
