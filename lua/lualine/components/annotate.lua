local M = require("lualine.component"):extend()

local defaults = {
  icon = "󰠮",
}

function M:init(options)
  M.super.init(self, options)
  self.options = vim.tbl_extend("keep", self.options or {}, defaults)
end

function M:update_status()
  if not package.loaded["annotate"] then
    return ""
  end

  local count = require("annotate").count()
  if count == 0 then
    return ""
  end

  return tostring(count)
end

return M
