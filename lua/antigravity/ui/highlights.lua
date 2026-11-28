local config = require("antigravity.config")

local M = {}

local function shift_rgb(color, delta)
  local r = math.min(255, math.max(0, math.floor(color / 65536) % 256 + delta))
  local g = math.min(255, math.max(0, math.floor(color / 256) % 256 + delta))
  local b = math.min(255, math.max(0, color % 256 + delta))
  return r * 65536 + g * 256 + b
end

function M.setup()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local user_bg_hl = { link = "CursorLine", default = true }
  local agent_bg_hl = { link = "Normal", default = true }

  if normal and normal.bg then
    local is_light = vim.o.background == "light"
    local user_delta = is_light and -12 or 12
    local agent_delta = is_light and -4 or -6
    user_bg_hl = { bg = shift_rgb(normal.bg, user_delta), default = true }
    agent_bg_hl = { bg = shift_rgb(normal.bg, agent_delta), default = true }
  end

  local groups = {
    AntigravityTitle = { link = "Title", default = true },
    AntigravityHeaderUser = { link = "Statement", default = true },
    AntigravityHeaderAgent = { link = "Function", default = true },
    AntigravityUserBg = user_bg_hl,
    AntigravityAgentBg = agent_bg_hl,
    AntigravityThought = { link = "Comment", default = true },
    AntigravityToolPending = { link = "DiagnosticWarn", default = true },
    AntigravityToolRunning = { link = "DiagnosticInfo", default = true },
    AntigravityToolDone = { link = "DiagnosticOk", default = true },
    AntigravityToolError = { link = "DiagnosticError", default = true },
    AntigravityStatusConnected = { link = "DiagnosticOk", default = true },
    AntigravityStatusStreaming = { link = "DiagnosticInfo", default = true },
    AntigravityStatusError = { link = "DiagnosticError", default = true },
    AntigravityMuted = { link = "Comment", default = true },
    AntigravitySignAdd = { link = "DiffAdd", default = true },
    AntigravitySignChange = { link = "DiffChange", default = true },
    AntigravitySignDelete = { link = "DiffDelete", default = true },
    AntigravityDiffAdd = { link = "DiffAdd", default = true },
    AntigravityDiffChange = { link = "DiffChange", default = true },
    AntigravityDiffDeleteVirtual = { link = "DiffDelete", default = true },
    AntigravityWinbar = { link = "StatusLine", default = true },
  }

  for name, opts in pairs(groups) do
    vim.api.nvim_set_hl(0, name, opts)
  end
end

---@return table<string, string>
function M.icons()
  if config.options.ui.use_nerd_icons then
    return {
      logo = "✦",
      user = "󰀄",
      agent = "✦",
      thought = "󰧑",
      pending = "○",
      running = "◐",
      done = "✓",
      error = "✗",
      model = "󰚩",
      file = "󰈙",
      diff = "",
      added = "+",
      modified = "~",
      deleted = "-",
    }
  end
  return {
    logo = "*",
    user = ">",
    agent = "*",
    thought = "~",
    pending = ".",
    running = "*",
    done = "+",
    error = "x",
    model = "M",
    file = "F",
    diff = "D",
    added = "+",
    modified = "~",
    deleted = "-",
  }
end

return M
