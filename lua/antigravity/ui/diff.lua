-- Changes overview drawer and side-by-side baseline diff viewer.

local config = require("antigravity.config")
local tracker = require("antigravity.tracker")
local highlights = require("antigravity.ui.highlights")

local M = {}

local NS = vim.api.nvim_create_namespace("antigravity_changes_ui")

---@type integer?
M._buf = nil
---@type integer?
M._win = nil
---@type table<integer, AntigravityTrackedFile>
M._line_map = {}

---@param text string
---@return string[]
local function to_lines(text)
  if not text or text == "" then
    return {}
  end
  local lines = vim.split(text, "\n", { plain = true })
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines, #lines)
  end
  return lines
end

---Open a side-by-side vimdiff tab comparing Antigravity's pre-edit baseline vs current file.
---@param path? string
function M.open_diff(path)
  if not path or path == "" then
    local cur = vim.api.nvim_buf_get_name(0)
    if cur ~= "" then
      path = cur
    else
      local changes = tracker.get_changes(false)
      if #changes > 0 then
        path = changes[1].path
      end
    end
  end

  if not path or path == "" then
    vim.notify("Antigravity: no changed file to diff", vim.log.levels.INFO)
    return
  end

  local norm = tracker.normalize_path(path)
  local entry = tracker.files[norm]
  if not entry then
    vim.notify("Antigravity: no tracked changes for " .. vim.fn.fnamemodify(norm, ":."), vim.log.levels.INFO)
    return
  end

  local rel = vim.fn.fnamemodify(norm, ":.")
  vim.cmd("tabnew")

  -- Left pane: baseline (read-only scratch buffer)
  local base_buf = vim.api.nvim_create_buf(false, true)
  local base_lines = to_lines(entry.baseline or "")
  if #base_lines == 0 then
    base_lines = { "" }
  end
  vim.api.nvim_buf_set_lines(base_buf, 0, -1, false, base_lines)
  vim.bo[base_buf].buftype = "nofile"
  vim.bo[base_buf].bufhidden = "wipe"
  vim.bo[base_buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, base_buf, "antigravity://baseline/" .. rel)
  local ft = vim.filetype.match({ filename = norm })
  if ft and ft ~= "" then
    vim.bo[base_buf].filetype = ft
  end

  vim.api.nvim_win_set_buf(0, base_buf)
  vim.cmd("diffthis")

  -- Right pane: actual file (or empty scratch if deleted)
  vim.cmd("rightbelow vsplit")
  if entry.status == "deleted" then
    local del_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[del_buf].buftype = "nofile"
    vim.bo[del_buf].bufhidden = "wipe"
    vim.bo[del_buf].modifiable = false
    pcall(vim.api.nvim_buf_set_name, del_buf, "antigravity://deleted/" .. rel)
    vim.api.nvim_win_set_buf(0, del_buf)
  else
    vim.cmd("edit " .. vim.fn.fnameescape(norm))
  end
  vim.cmd("diffthis")
end

---Render the Changes overview buffer.
function M.render()
  if not M._buf or not vim.api.nvim_buf_is_valid(M._buf) then
    return
  end

  local icons = highlights.icons()
  local changes = tracker.get_changes(false)
  M._line_map = {}

  local lines = {
    string.format(" %s Antigravity Changed Files (%d)", icons.diff, #changes),
    " <CR>:open  d:diff  a:accept  A:accept-all  r:revert  R:refresh  q:close",
    string.rep("─", 72),
  }

  if #changes == 0 then
    table.insert(lines, "  No unaccepted Antigravity changes tracked yet.")
    table.insert(lines, "  (Both open buffers and files opened later will be tracked automatically.)")
  else
    for _, c in ipairs(changes) do
      local rel = vim.fn.fnamemodify(c.path, ":.")
      local badge = c.status == "created" and "[A]" or (c.status == "deleted" and "[D]" or "[M]")
      local open_tag = tracker.find_open_buffer(c.path) and "open" or "unopened"
      local line_str = string.format("  %s %-42s +%d -%d  (%s)", badge, rel, c.added, c.removed, open_tag)
      table.insert(lines, line_str)
      M._line_map[#lines] = c
    end
  end

  vim.bo[M._buf].modifiable = true
  vim.api.nvim_buf_set_lines(M._buf, 0, -1, false, lines)
  vim.bo[M._buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(M._buf, NS, 0, -1)
  vim.api.nvim_buf_add_highlight(M._buf, NS, "AntigravityTitle", 0, 0, -1)
  vim.api.nvim_buf_add_highlight(M._buf, NS, "AntigravityMuted", 1, 0, -1)
  vim.api.nvim_buf_add_highlight(M._buf, NS, "AntigravityMuted", 2, 0, -1)

  for lnum, c in pairs(M._line_map) do
    local hl = c.status == "created" and "AntigravitySignAdd"
      or (c.status == "deleted" and "AntigravitySignDelete" or "AntigravitySignChange")
    vim.api.nvim_buf_add_highlight(M._buf, NS, hl, lnum - 1, 2, 5)
  end
end

---@return AntigravityTrackedFile?
local function entry_under_cursor()
  if not M._win or not vim.api.nvim_win_is_valid(M._win) then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(M._win)[1]
  return M._line_map[lnum]
end

---Find a non-plugin editor window to open files into.
---@return integer?
local function find_editor_win()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= M._win then
      local buf = vim.api.nvim_win_get_buf(win)
      local bt = vim.bo[buf].buftype
      local ft = vim.bo[buf].filetype
      if bt == "" and ft ~= "antigravity-chat" and ft ~= "antigravity-input" and ft ~= "antigravity-changes" then
        return win
      end
    end
  end
  return nil
end

---Open or toggle the Changes overview panel.
function M.toggle()
  if M._win and vim.api.nvim_win_is_valid(M._win) then
    vim.api.nvim_win_close(M._win, true)
    M._win = nil
    return
  end
  M.open()
end

function M.open()
  if M._win and vim.api.nvim_win_is_valid(M._win) then
    vim.api.nvim_set_current_win(M._win)
    M.render()
    return
  end

  if not M._buf or not vim.api.nvim_buf_is_valid(M._buf) then
    M._buf = vim.api.nvim_create_buf(false, true)
    vim.bo[M._buf].buftype = "nofile"
    vim.bo[M._buf].bufhidden = "hide"
    vim.bo[M._buf].swapfile = false
    vim.bo[M._buf].filetype = "antigravity-changes"

    local map = function(lhs, fn)
      vim.keymap.set("n", lhs, fn, { buffer = M._buf, silent = true, nowait = true })
    end

    map("q", function() M.toggle() end)
    map("<Esc>", function() M.toggle() end)
    map("R", function() M.render() end)

    map("<CR>", function()
      local entry = entry_under_cursor()
      if not entry then
        return
      end
      local target_win = find_editor_win()
      if target_win then
        vim.api.nvim_set_current_win(target_win)
      else
        vim.cmd("aboveleft split")
      end
      vim.cmd("edit " .. vim.fn.fnameescape(entry.path))
      if #entry.hunks > 0 then
        pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, entry.hunks[1].start_b), 0 })
      end
    end)

    map("d", function()
      local entry = entry_under_cursor()
      if entry then
        M.open_diff(entry.path)
      end
    end)

    map("a", function()
      local entry = entry_under_cursor()
      if entry then
        tracker.accept(entry.path)
        M.render()
      end
    end)

    map("A", function()
      tracker.accept(nil)
      M.render()
    end)

    map("r", function()
      local entry = entry_under_cursor()
      if not entry then
        return
      end
      local rel = vim.fn.fnamemodify(entry.path, ":.")
      vim.ui.select({ "Yes, revert " .. rel, "Cancel" }, {
        prompt = "Revert Antigravity changes to " .. rel .. "?",
      }, function(choice)
        if choice and choice:match("^Yes") then
          local ok, err = tracker.revert(entry.path)
          if not ok then
            vim.notify("Antigravity: revert failed: " .. tostring(err), vim.log.levels.ERROR)
          end
          M.render()
        end
      end)
    end)
  end

  vim.cmd("botright 12split")
  M._win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(M._win, M._buf)
  vim.wo[M._win].number = false
  vim.wo[M._win].relativenumber = false
  vim.wo[M._win].signcolumn = "no"
  vim.wo[M._win].winfixheight = true
  M.render()
end

return M
