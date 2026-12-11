local H = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local config = require("annotate.config")

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      config.setup({
        types = {
          { key = "a", name = "A", icon = "1", hl = "Comment", export = { prompt = "" } },
          { key = "b", name = "B", icon = "2", hl = "Comment", export = { prompt = "" } },
          { key = "c", name = "C", icon = "3", hl = "Comment", export = { prompt = "" } },
        },
      })
    end,
    post_case = function()
      package.loaded.snacks = nil
      config.setup()
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

T["title lists every type with the current one in brackets"] = function()
  local types = config.options.types

  eq(config.resolve(config.options.input.title, types[2], config.options.input.keys, types, 2), "1 A · [2 B] [here] · 3 C")
end

T["title falls back to the current type when it does not fit"] = function()
  local input = require("annotate.input")
  local types = config.options.types

  eq(input.title(types, 2, 30), "1 A · [2 B] [here] · 3 C")
  eq(input.title(types, 2, 22), "… [2 B] [here] · 3 C")
  eq(input.title(types, 2, 12), "… [2 B] [here] …")
end

T["the title shows the current type as a badge"] = function()
  local input = require("annotate.input")
  local types = config.options.types

  eq(input.paint("1 A · [2 B] [here] · 3 C", types[2]), {
    { " 1 A · ", "FloatTitle" },
    { " 2 B ", "AnnotateBBadge" },
    { " [here]", "AnnotateBTitle" },
    { " · 3 C ", "FloatTitle" },
  })
  eq(input.paint("2 B", types[2])[2], { " 2 B ", "AnnotateBBadge" })
  eq(input.paint("custom", types[2]), "custom")
end

T["the footer names the location of a new note"] = function()
  H.snacks()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two" })
  require("annotate.input").open({ type = "a", location = { file = "lua/a.lua", line = 1, line_end = 2 } }, function() end)

  local footer = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win()).footer
  eq(footer[1][1], " lua/a.lua:1-2 ")
  eq(vim.wo.winhighlight:find("FloatBorder:AnnotateABorder", 1, true) ~= nil, true)
end

T["the footer lists the hint keys the input has use for"] = function()
  local fake = H.snacks()
  local input = require("annotate.input")

  input.open({ type = "a" }, function() end)
  eq(fake.win.opts.footer_keys, { "<C-n>", "<C-k>", "<C-s>" })
  eq(fake.win.opts.footer, nil)
  fake.win.close()

  input.open({ title = "Free text" }, function() end)
  eq(fake.win.opts.footer_keys, { "<C-s>" })
  fake.win.close()

  config.options.types[1].reaches = { "here", "pattern" }
  input.open({ type = "a" }, function() end)
  eq(fake.win.opts.footer_keys, { "<C-n>", "<C-l>", "<C-k>", "<C-s>" })
  fake.win.close()

  config.options.input.footer = " custom "
  input.open({ type = "a" }, function() end)
  eq({ fake.win.opts.footer, fake.win.opts.footer_keys }, { " custom ", nil })
  fake.win.close()
  vim.cmd.stopinsert()
end

T["title names the reach when the type has several"] = function()
  local t = { key = "a", name = "A", icon = "1", reaches = { "here", "pattern" } }

  eq(config.resolve(config.options.input.title, t, config.options.input.keys, { t }, 1, "pattern"), "[1 A] [pattern]")
  eq(require("annotate.input").title({ t }, 1, 5, "pattern"), "[1 A] [pattern]")
end

---@param lines string[]
---@return integer
local function buffer(lines)
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype = "lua"

  return bufnr
end

T["prefill fences the annotated lines with the filetype"] = function()
  local input = require("annotate.input")
  local bufnr = buffer({ "one", "two", "three" })

  eq(input.prefill(bufnr, { file = "a.lua", line = 2, line_end = 3 }), { "```lua", "two", "three", "```" })
  eq(input.prefill(bufnr, { file = "a.lua", line = 1 }), { "```lua", "one", "```" })
  eq(input.prefill(bufnr, { file = "a.lua", line = 0 }), nil)
  eq(input.prefill(bufnr, { line = 0 }), nil)
end

T["prefill fences lines holding backticks with a longer fence"] = function()
  eq(require("annotate.input").prefill(buffer({ "```lua" }), { file = "a.md", line = 1 }), { "````lua", "```lua", "````" })
end

T["a prefill type opens with the selection and the cursor inside the block"] = function()
  config.setup({
    types = {
      { key = "a", name = "A", icon = "1", hl = "Comment", export = { prompt = "" } },
      { key = "r", name = "R", icon = "2", hl = "Comment", export = { prompt = "" }, prefill = "selection" },
    },
  })
  local fake = H.snacks()
  vim.api.nvim_set_current_buf(buffer({ "one", "two" }))

  require("annotate.input").open({ type = "r", location = { file = "a.lua", line = 2 } }, function() end)

  eq(vim.api.nvim_buf_get_lines(fake.win.buf, 0, -1, false), { "```lua", "two", "```" })
  eq(vim.api.nvim_win_get_cursor(fake.win.win), { 2, 0 })
  package.loaded.snacks = nil
end

T["cycling into a prefill type fills only an empty input"] = function()
  config.setup({
    types = {
      { key = "a", name = "A", icon = "1", hl = "Comment", export = { prompt = "" } },
      { key = "r", name = "R", icon = "2", hl = "Comment", export = { prompt = "" }, prefill = "selection" },
    },
  })
  local fake = H.snacks()
  vim.api.nvim_set_current_buf(buffer({ "one", "two" }))
  local keys = config.options.input.keys

  require("annotate.input").open({ type = "a", location = { file = "a.lua", line = 1, line_end = 2 } }, function() end)
  eq(vim.api.nvim_buf_get_lines(fake.win.buf, 0, -1, false), { "" })

  H.press(fake, keys.cycle)
  eq(vim.api.nvim_buf_get_lines(fake.win.buf, 0, -1, false), { "```lua", "one", "two", "```" })

  vim.api.nvim_buf_set_lines(fake.win.buf, 0, -1, false, { "mine" })
  H.press(fake, keys.cycle)
  H.press(fake, keys.cycle)
  eq(vim.api.nvim_buf_get_lines(fake.win.buf, 0, -1, false), { "mine" })
  vim.cmd.stopinsert()
  package.loaded.snacks = nil
end

T["describe lists the export and forge prompts of the type at the reach"] = function()
  local t = {
    key = "a",
    name = "A",
    icon = "1",
    reaches = { "here", "pattern" },
    export = { prompt = "fix it", reach = { pattern = "fix every one" } },
    external = { prompt = "" },
  }

  eq(require("annotate.input").describe(t, "pattern"), {
    "## 1 A · [pattern]",
    "",
    "**Export**",
    "",
    "fix every one",
    "",
    "**Forge**",
    "",
    "_none_",
    "",
    "Reaches: here · [pattern]",
  })
end

T["the describe key toggles the description, following the type while open"] = function()
  config.setup({
    types = {
      { key = "a", name = "A", icon = "1", hl = "Comment", export = { prompt = "first" }, external = { prompt = "" } },
      { key = "b", name = "B", icon = "2", hl = "Comment", export = { prompt = "second" }, external = { prompt = "" } },
    },
  })
  local fake = H.snacks()
  local keys = config.options.input.keys

  require("annotate.input").open({ type = "a" }, function() end)
  H.press(fake, keys.describe)
  eq(vim.api.nvim_buf_get_lines(fake.panel.buf, 0, -1, false)[5], "first")

  H.press(fake, keys.cycle)
  eq(vim.api.nvim_buf_get_lines(fake.panel.buf, 0, -1, false)[5], "second")

  H.press(fake, keys.describe)
  eq(fake.panel.valid(), false)
  vim.cmd.stopinsert()
end

T["a titled input calls back with the empty text on submit and nils on close"] = function()
  local fake = H.snacks()
  local keys = config.options.input.keys
  local results = {}
  local function open()
    require("annotate.input").open({ title = "Review note" }, function(...)
      table.insert(results, { ... })
    end)
  end

  open()
  H.press(fake, keys.submit)
  open()
  H.press(fake, keys.close)
  vim.wait(100, function()
    return #results == 2
  end)

  eq(results, { { nil, "" }, {} })
end

return T
