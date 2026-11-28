-- ACP (Agent Client Protocol) JSON-RPC 2.0 stdio transport over vim.uv pipes.

local uv = vim.uv or vim.loop

---@class AntigravityAcpClient
---@field cmd string[]
---@field cwd string
---@field handle? uv_process_t
---@field pid? integer
---@field stdin? uv_pipe_t
---@field stdout? uv_pipe_t
---@field stderr? uv_pipe_t
---@field next_id integer
---@field pending table<integer, { method: string, cb: fun(err?: table, result?: any), timer?: uv_timer_t }>
---@field handlers table<string, fun(params: any, reply: fun(result?: any, err?: table))>
---@field on_notification? fun(method: string, params: any)
---@field on_exit? fun(code: integer, signal: integer, stderr: string[])
---@field rx_buf string
---@field stderr_lines string[]
---@field stopped boolean
local AcpClient = {}
AcpClient.__index = AcpClient

local MAX_STDERR_LINES = 80

---Create a new ACP client instance (does not spawn until `start()` is called).
---@param opts { cmd: string[], cwd?: string, handlers?: table, on_notification?: fun(method: string, params: any), on_exit?: fun(code: integer, signal: integer, stderr: string[]) }
---@return AntigravityAcpClient
function AcpClient.new(opts)
  local self = setmetatable({}, AcpClient)
  self.cmd = vim.deepcopy(opts.cmd or { "agy", "acp" })
  self.cwd = opts.cwd or vim.fn.getcwd()
  self.next_id = 1
  self.pending = {}
  self.handlers = opts.handlers or {}
  self.on_notification = opts.on_notification
  self.on_exit = opts.on_exit
  self.rx_buf = ""
  self.stderr_lines = {}
  self.stopped = false
  return self
end

---@return boolean
function AcpClient:is_running()
  return self.handle ~= nil and not self.stopped
end

---@param line string
function AcpClient:_push_stderr(line)
  if line == "" then
    return
  end
  table.insert(self.stderr_lines, line)
  if #self.stderr_lines > MAX_STDERR_LINES then
    table.remove(self.stderr_lines, 1)
  end
end

---@param payload table
function AcpClient:_write_json(payload)
  if not self:is_running() or not self.stdin then
    return false, "ACP process is not running"
  end
  local ok, encoded = pcall(vim.json.encode, payload)
  if not ok then
    return false, "JSON encode failed: " .. tostring(encoded)
  end
  self.stdin:write(encoded .. "\n")
  return true
end

---@param msg table
function AcpClient:_dispatch_message(msg)
  -- Response to one of our outgoing requests
  if msg.id ~= nil and msg.method == nil then
    local entry = self.pending[msg.id]
    if not entry then
      return
    end
    self.pending[msg.id] = nil
    if entry.timer then
      entry.timer:stop()
      entry.timer:close()
    end
    if msg.error ~= nil then
      entry.cb(msg.error, nil)
    else
      entry.cb(nil, msg.result)
    end
    return
  end

  -- Incoming request from agent (has both id and method)
  if msg.id ~= nil and msg.method ~= nil then
    local req_id = msg.id
    local handler = self.handlers[msg.method]
    local replied = false
    local function reply(result, err)
      if replied then
        return
      end
      replied = true
      if err then
        self:_write_json({
          jsonrpc = "2.0",
          id = req_id,
          error = err,
        })
      else
        self:_write_json({
          jsonrpc = "2.0",
          id = req_id,
          result = result == nil and vim.empty_dict() or result,
        })
      end
    end

    if not handler then
      reply(nil, { code = -32601, message = "Method not supported by Neovim client: " .. tostring(msg.method) })
      return
    end

    local ok, herr = pcall(handler, msg.params or {}, reply)
    if not ok then
      reply(nil, { code = -32603, message = "Client handler error: " .. tostring(herr) })
    end
    return
  end

  -- Notification from agent (has method, no id)
  if msg.method ~= nil and self.on_notification then
    self.on_notification(msg.method, msg.params or {})
  end
end

---@param chunk string
function AcpClient:_on_stdout_chunk(chunk)
  self.rx_buf = self.rx_buf .. chunk
  while true do
    local nl = self.rx_buf:find("\n", 1, true)
    if not nl then
      break
    end
    local line = self.rx_buf:sub(1, nl - 1):gsub("\r$", "")
    self.rx_buf = self.rx_buf:sub(nl + 1)
    if line ~= "" then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok and type(decoded) == "table" then
        vim.schedule(function()
          self:_dispatch_message(decoded)
        end)
      else
        self:_push_stderr("Invalid JSON from ACP: " .. line)
      end
    end
  end
end

---Spawn the ACP subprocess and begin reading stdio.
---@return boolean ok, string? err
function AcpClient:start()
  if self:is_running() then
    return true
  end

  local bin = self.cmd[1]
  if vim.fn.executable(bin) ~= 1 then
    return false, string.format("Executable '%s' not found in PATH", tostring(bin))
  end

  local args = {}
  for i = 2, #self.cmd do
    table.insert(args, self.cmd[i])
  end

  local stdin = uv.new_pipe(false)
  local stdout = uv.new_pipe(false)
  local stderr = uv.new_pipe(false)

  self.stdin = stdin
  self.stdout = stdout
  self.stderr = stderr
  self.stopped = false
  self.rx_buf = ""
  self.stderr_lines = {}

  local handle, pid_or_err = uv.spawn(bin, {
    args = args,
    cwd = self.cwd,
    stdio = { stdin, stdout, stderr },
  }, function(code, signal)
    vim.schedule(function()
      self:_handle_exit(code, signal)
    end)
  end)

  if not handle then
    pcall(function() stdin:close() end)
    pcall(function() stdout:close() end)
    pcall(function() stderr:close() end)
    self.stdin, self.stdout, self.stderr = nil, nil, nil
    return false, "Failed to spawn '" .. bin .. "': " .. tostring(pid_or_err)
  end

  self.handle = handle
  self.pid = pid_or_err

  stdout:read_start(function(err, data)
    if err then
      self:_push_stderr("stdout read error: " .. tostring(err))
      return
    end
    if data then
      self:_on_stdout_chunk(data)
    end
  end)

  stderr:read_start(function(err, data)
    if err then
      return
    end
    if data then
      for line in data:gmatch("[^\r\n]+") do
        self:_push_stderr(line)
      end
    end
  end)

  return true
end

---@param code integer
---@param signal integer
function AcpClient:_handle_exit(code, signal)
  self.stopped = true
  self.handle = nil
  self.pid = nil

  local close_pipe = function(p)
    if p and not p:is_closing() then
      pcall(function()
        p:read_stop()
        p:close()
      end)
    end
  end
  close_pipe(self.stdin)
  close_pipe(self.stdout)
  close_pipe(self.stderr)
  self.stdin, self.stdout, self.stderr = nil, nil, nil

  local pending = self.pending
  self.pending = {}
  local err_msg = string.format("ACP process exited (code=%s, signal=%s)", tostring(code), tostring(signal))
  if #self.stderr_lines > 0 then
    err_msg = err_msg .. ": " .. self.stderr_lines[#self.stderr_lines]
  end
  for _, entry in pairs(pending) do
    if entry.timer then
      entry.timer:stop()
      entry.timer:close()
    end
    entry.cb({ code = -32000, message = err_msg }, nil)
  end

  if self.on_exit then
    self.on_exit(code, signal, vim.deepcopy(self.stderr_lines))
  end
end

---Send a JSON-RPC request to the ACP server.
---@param method string
---@param params? table
---@param cb fun(err?: table, result?: any)
---@param timeout_ms? integer Optional timeout in ms (0 or nil = no timeout)
function AcpClient:request(method, params, cb, timeout_ms)
  if not self:is_running() then
    cb({ code = -32000, message = "ACP server is not running" }, nil)
    return
  end

  local id = self.next_id
  self.next_id = self.next_id + 1

  local entry = { method = method, cb = cb }
  if timeout_ms and timeout_ms > 0 then
    local timer = uv.new_timer()
    entry.timer = timer
    timer:start(timeout_ms, 0, function()
      vim.schedule(function()
        if self.pending[id] then
          self.pending[id] = nil
          timer:stop()
          timer:close()
          cb({ code = -32001, message = string.format("ACP request '%s' timed out after %dms", method, timeout_ms) }, nil)
        end
      end)
    end)
  end

  self.pending[id] = entry

  local ok, werr = self:_write_json({
    jsonrpc = "2.0",
    id = id,
    method = method,
    params = params == nil and vim.empty_dict() or params,
  })
  if not ok then
    self.pending[id] = nil
    if entry.timer then
      entry.timer:stop()
      entry.timer:close()
    end
    cb({ code = -32000, message = werr or "Write failed" }, nil)
  end
end

---Send a JSON-RPC notification to the ACP server.
---@param method string
---@param params? table
---@return boolean, string?
function AcpClient:notify(method, params)
  return self:_write_json({
    jsonrpc = "2.0",
    method = method,
    params = params == nil and vim.empty_dict() or params,
  })
end

---Stop the ACP subprocess gracefully.
function AcpClient:stop()
  if self.stopped then
    return
  end
  self.stopped = true
  if self.handle and not self.handle:is_closing() then
    pcall(function()
      self.handle:kill("sigterm")
    end)
  end
  if self.stdin and not self.stdin:is_closing() then
    pcall(function()
      self.stdin:close()
    end)
  end
end

return AcpClient
