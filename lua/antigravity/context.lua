-- Collects editor context (open buffers, active file, visual selection,
-- LSP diagnostics, and @mentions) to attach to Antigravity prompts.

local config = require("antigravity.config")
local tracker = require("antigravity.tracker")

local M = {}

---@class AntigravityPromptContext
---@field cwd string
---@field current_file? string
---@field cursor_line? integer
---@field open_buffers string[]
---@field selection? { path: string, start_line: integer, end_line: integer, text: string, filetype: string }

---Return a list of open listed file buffer paths (relative to cwd when possible).
---@param cwd? string
---@return { bufnr: integer, path: string, relpath: string, modified: boolean, filetype: string }[]
function M.get_open_buffers(cwd)
  cwd = cwd or vim.fn.getcwd()
  local out = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buflisted and vim.bo[bufnr].buftype == "" then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= "" then
        local rel = vim.fn.fnamemodify(name, ":.")
        table.insert(out, {
          bufnr = bufnr,
          path = name,
          relpath = rel,
          modified = vim.bo[bufnr].modified,
          filetype = vim.bo[bufnr].filetype or "",
        })
      end
    end
  end
  return out
end

---Capture current visual selection (or specified range) from a buffer.
---@param bufnr? integer
---@param line1? integer
---@param line2? integer
---@return { path: string, relpath: string, start_line: integer, end_line: integer, text: string, filetype: string }?
function M.get_range_context(bufnr, line1, line2)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  local start_l = line1 or vim.fn.line("'<")
  local end_l = line2 or vim.fn.line("'>")
  if start_l <= 0 or end_l <= 0 then
    return nil
  end
  if start_l > end_l then
    start_l, end_l = end_l, start_l
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, start_l - 1, end_l, false)
  if #lines == 0 then
    return nil
  end
  return {
    path = name,
    relpath = name ~= "" and vim.fn.fnamemodify(name, ":.") or "[No Name]",
    start_line = start_l,
    end_line = end_l,
    text = table.concat(lines, "\n"),
    filetype = vim.bo[bufnr].filetype or "",
  }
end

---Format LSP diagnostics for a buffer (or all open buffers if bufnr is nil).
---@param bufnr? integer
---@return string
function M.format_diagnostics(bufnr)
  local diags = vim.diagnostic.get(bufnr)
  if #diags == 0 then
    return "No LSP diagnostics found."
  end
  local sev_names = {
    [vim.diagnostic.severity.ERROR] = "ERROR",
    [vim.diagnostic.severity.WARN] = "WARN",
    [vim.diagnostic.severity.INFO] = "INFO",
    [vim.diagnostic.severity.HINT] = "HINT",
  }
  local lines = {}
  for _, d in ipairs(diags) do
    local bname = d.bufnr and vim.api.nvim_buf_get_name(d.bufnr) or ""
    local rel = bname ~= "" and vim.fn.fnamemodify(bname, ":.") or "[buffer]"
    local sev = sev_names[d.severity] or "DIAG"
    table.insert(lines, string.format("- [%s] %s:%d:%d %s", sev, rel, d.lnum + 1, d.col + 1, d.message))
  end
  return table.concat(lines, "\n")
end

---@param path string
---@return string?
local function read_file_capped(path)
  local max_bytes = config.options.context.max_file_bytes or 120000
  local bufnr = tracker.find_open_buffer(path)
  local content
  if bufnr then
    content = tracker.get_buffer_text(bufnr)
  else
    content = tracker.read_disk(path)
  end
  if not content then
    return nil
  end
  if #content > max_bytes then
    return content:sub(1, max_bytes) .. "\n... [truncated]"
  end
  return content
end

---Expand `@mentions` and editor context into ACP prompt content blocks (`{ type = "text", text = ... }`).
---@param raw_prompt string
---@param opts? { active_bufnr?: integer, active_cursor?: integer[], selection?: table, extra_files?: string[] }
---@return table[] prompt_blocks, string[] attached_labels
function M.build_prompt_blocks(raw_prompt, opts)
  opts = opts or {}
  local blocks = {}
  local attached = {}
  local cwd = vim.fn.getcwd()
  local ctx_parts = {}

  local active_bufnr = opts.active_bufnr
  local active_name = ""
  if active_bufnr and vim.api.nvim_buf_is_valid(active_bufnr) and vim.bo[active_bufnr].buftype == "" then
    active_name = vim.api.nvim_buf_get_name(active_bufnr)
  end

  if config.options.context.include_cursor_location and active_name ~= "" then
    local rel = vim.fn.fnamemodify(active_name, ":.")
    local line = opts.active_cursor and opts.active_cursor[1] or 1
    table.insert(ctx_parts, string.format("Active file: %s (cursor at line %d)", rel, line))
  end

  if config.options.context.include_open_buffers_list then
    local open_bufs = M.get_open_buffers(cwd)
    if #open_bufs > 0 then
      local list = {}
      for _, b in ipairs(open_bufs) do
        table.insert(list, b.relpath .. (b.modified and " [modified]" or ""))
      end
      table.insert(ctx_parts, "Open buffers in Neovim: " .. table.concat(list, ", "))
    end
  end

  if opts.selection then
    local sel = opts.selection
    table.insert(attached, string.format("%s:%d-%d", sel.relpath, sel.start_line, sel.end_line))
    table.insert(ctx_parts, string.format(
      "Selected code (%s:%d-%d):\n```%s\n%s\n```",
      sel.relpath,
      sel.start_line,
      sel.end_line,
      sel.filetype or "",
      sel.text
    ))
  end

  -- Expand explicit @mentions in prompt text
  local seen_files = {}
  local function attach_file(path, label)
    local norm = tracker.normalize_path(path)
    if norm == "" or seen_files[norm] then
      return
    end
    local content = read_file_capped(norm)
    if not content then
      return
    end
    seen_files[norm] = true
    local rel = vim.fn.fnamemodify(norm, ":.")
    table.insert(attached, label or rel)
    local ft = vim.filetype.match({ filename = norm }) or ""
    table.insert(ctx_parts, string.format("File `%s`:\n```%s\n%s\n```", rel, ft, content))
  end

  if raw_prompt:find("@buffers", 1, true) then
    for _, b in ipairs(M.get_open_buffers(cwd)) do
      attach_file(b.path, b.relpath)
    end
  end

  if raw_prompt:find("@file", 1, true) or raw_prompt:find("@this", 1, true) then
    if active_name ~= "" then
      attach_file(active_name)
    end
  end

  if raw_prompt:find("@diagnostics", 1, true) then
    table.insert(attached, "diagnostics")
    table.insert(ctx_parts, "Current LSP Diagnostics:\n" .. M.format_diagnostics(active_bufnr))
  end

  if raw_prompt:find("@changes", 1, true) then
    local changes = tracker.get_changes(false)
    if #changes > 0 then
      local clines = { "Currently tracked Antigravity changes:" }
      for _, c in ipairs(changes) do
        table.insert(clines, string.format("- %s (%s, +%d/-%d)", vim.fn.fnamemodify(c.path, ":."), c.status, c.added, c.removed))
      end
      table.insert(attached, "changes")
      table.insert(ctx_parts, table.concat(clines, "\n"))
    end
  end

  -- Match @path/to/file tokens
  for token in raw_prompt:gmatch("@([%w%._%-%/\\]+)") do
    if token ~= "buffers" and token ~= "file" and token ~= "this" and token ~= "diagnostics" and token ~= "changes" and token ~= "selection" then
      local candidate = vim.fn.filereadable(token) == 1 and token or (cwd .. "/" .. token)
      if vim.fn.filereadable(candidate) == 1 then
        attach_file(candidate, token)
      end
    end
  end

  if opts.extra_files then
    for _, p in ipairs(opts.extra_files) do
      attach_file(p)
    end
  end

  if #ctx_parts > 0 then
    table.insert(blocks, {
      type = "text",
      text = "<editor_context>\n" .. table.concat(ctx_parts, "\n\n") .. "\n</editor_context>",
    })
  end

  table.insert(blocks, {
    type = "text",
    text = raw_prompt,
  })

  return blocks, attached
end

return M
