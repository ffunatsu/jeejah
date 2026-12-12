-- jeejah: Minimal, portable nREPL server for Lua (5.1 - 5.4) and LuaJIT
local bencode = require("bencode")

local M = {
   _VERSION = "0.4.0",
}

local load_fn = loadstring or load
local unpack_fn = unpack or table.unpack

local function generate_id(state)
   state.id_counter = (state.id_counter or 0) + 1
   return string.format("jeejah-%d-%d", os.time(), state.id_counter)
end

local function make_reply(msg, fields)
   local reply = {}
   for k, v in pairs(fields) do
      reply[k] = v
   end
   if msg.id then
      reply.id = msg.id
   end
   if msg.session then
      reply.session = msg.session
   end
   return reply
end

local function format_values(fennel_mod, ...)
   local n = select("#", ...)
   if n == 0 then
      return "nil"
   end
   local parts = {}
   for i = 1, n do
      local v = select(i, ...)
      if fennel_mod and fennel_mod.view then
         parts[#parts + 1] = fennel_mod.view(v)
      else
         parts[#parts + 1] = tostring(v)
      end
   end
   return table.concat(parts, " ")
end

local function eval_lua(code, env)
   local fn, err = load_fn("return " .. code, "nrepl", "t", env)
   if not fn then
      fn, err = load_fn(code, "nrepl", "t", env)
   end
   if not fn then
      return false, err
   end
   return pcall(fn)
end

local function get_fennel_repl(state, session_id)
   local key = session_id or "__default__"
   if state.fennel_repls[key] then
      return state.fennel_repls[key]
   end

   local fennel_mod = state.fennel
   local repl_state = { last_values = nil, last_err = nil }

   local co = coroutine.create(function()
      fennel_mod.repl({
         env = state.env,
         readChunk = function()
            return coroutine.yield()
         end,
         onValues = function(vals)
            repl_state.last_values = vals
         end,
         onError = function(err_type, err_msg)
            repl_state.last_err = tostring(err_type) .. ": " .. tostring(err_msg)
         end,
         pp = fennel_mod.view,
      })
   end)
   coroutine.resume(co)

   repl_state.eval = function(code)
      repl_state.last_values = nil
      repl_state.last_err = nil
      local ok, res = coroutine.resume(co, code .. "\n")
      if not ok then
         return false, res
      end
      if repl_state.last_err then
         return false, repl_state.last_err
      end
      if repl_state.last_values then
         return true, table.concat(repl_state.last_values, " ")
      end
      return true, "nil"
   end

   state.fennel_repls[key] = repl_state
   return repl_state
end

local function eval_code(state, code, msg)
   local use_fennel = state.opts.fennel
   if msg.fennel ~= nil then
      use_fennel = (msg.fennel == 1 or msg.fennel == true or msg.fennel == "true")
   end

   local fennel_mod = state.fennel
   if use_fennel and fennel_mod then
      local repl = get_fennel_repl(state, msg.session)
      return repl.eval(code)
   else
      return eval_lua(code, state.env)
   end
end

local function with_captured_output(send_fn, msg, fn)
   local orig_print = _G.print
   local orig_write = io.write

   _G.print = function(...)
      local n = select("#", ...)
      local parts = {}
      for i = 1, n do
         parts[i] = tostring(select(i, ...))
      end
      send_fn(make_reply(msg, { out = table.concat(parts, "\t") .. "\n" }))
   end

   io.write = function(...)
      local n = select("#", ...)
      local parts = {}
      for i = 1, n do
         parts[i] = tostring(select(i, ...))
      end
      send_fn(make_reply(msg, { out = table.concat(parts) }))
   end

   local results = { pcall(fn) }
   _G.print = orig_print
   io.write = orig_write

   if not results[1] then
      return false, results[2]
   end
   return unpack_fn(results, 2)
end

function M.new_state(opts)
   opts = opts or {}
   local fennel_mod = nil
   if opts.fennel ~= false then
      local ok, mod = pcall(require, "fennel")
      if ok then
         fennel_mod = mod
      end
   end

   local env = opts.env or _G
   return {
      opts = opts,
      env = env,
      fennel = fennel_mod,
      sessions = {},
      fennel_repls = {},
      id_counter = 0,
   }
end

local SUPPORTED_OPS = {
   clone = {},
   close = {},
   describe = {},
   eval = {},
   ["load-file"] = {},
   ["ls-sessions"] = {},
   interrupt = {},
   stdin = {},
}

function M.handle_message(state, msg, send_fn)
   if state.opts.debug then
      io.stderr:write("[jeejah recv] op=" .. tostring(msg.op) .. " id=" .. tostring(msg.id) .. " code=" .. tostring(msg.code) .. "\n")
   end
   local op = msg.op
   if op == "clone" then
      local sid = generate_id(state)
      state.sessions[sid] = true
      send_fn(make_reply(msg, { ["new-session"] = sid, status = { "done" } }))
   elseif op == "close" then
      if msg.session then
         state.sessions[msg.session] = nil
      end
      send_fn(make_reply(msg, { status = { "done" } }))
   elseif op == "ls-sessions" then
      local list = {}
      for sid in pairs(state.sessions) do
         list[#list + 1] = sid
      end
      table.sort(list)
      send_fn(make_reply(msg, { sessions = list, status = { "done" } }))
   elseif op == "describe" then
      local versions = {
         jeejah = { ["version-string"] = M._VERSION },
         lua = { ["version-string"] = _VERSION },
         nrepl = { major = 1, minor = 0, incremental = 0, ["version-string"] = "1.0.0" },
      }
      if state.fennel and state.fennel.version then
         versions.fennel = { ["version-string"] = state.fennel.version }
      end
      send_fn(make_reply(msg, {
         ops = SUPPORTED_OPS,
         versions = versions,
         status = { "done" },
      }))
   elseif op == "eval" or op == "load-file" then
      local code = msg.code or msg.file or ""
      local ok, res_or_err = with_captured_output(send_fn, msg, function()
         local eval_res = { eval_code(state, code, msg) }
         if not eval_res[1] then
            return nil, eval_res[2]
         end
         if type(eval_res[2]) == "string" and state.opts.fennel and msg.fennel ~= 0 then
            return true, eval_res[2]
         end
         return true, format_values(state.fennel, unpack_fn(eval_res, 2))
      end)

      if ok then
         send_fn(make_reply(msg, {
            value = res_or_err,
            ns = "user",
            status = { "done" },
         }))
      else
         send_fn(make_reply(msg, {
            err = tostring(res_or_err) .. "\n",
            ex = tostring(res_or_err),
            status = { "eval-error", "done" },
         }))
      end
   elseif op == "interrupt" or op == "stdin" then
      send_fn(make_reply(msg, { status = { "done" } }))
   else
      send_fn(make_reply(msg, {
         status = { "error", "unknown-op", "done" },
      }))
   end
end

function M.server(port, opts)
   local ok_sock, socket = pcall(require, "socket")
   if not ok_sock then
      if type(jit) == "table" then
         socket = require("ffi_socket")
      else
         return nil, "luasocket ('socket' module) is required on standard Lua (or run with LuaJIT)"
      end
   end
   opts = opts or {}
   port = port or 7888
   local host = opts.host or "127.0.0.1"

   local srv, err = socket.bind(host, port)
   if not srv then
      return nil, err
   end
   srv:settimeout(0)

   local _, actual_port = srv:getsockname()
   local port_file = opts.port_file
   if port_file == nil then
      port_file = ".nrepl-port"
   end
   if port_file then
      local f = io.open(port_file, "w")
      if f then
         f:write(tostring(actual_port))
         f:close()
      end
   end

   local state = M.new_state(opts)
   local clients = {}
   local buffers = {}

   local function remove_client(c)
      for i, client in ipairs(clients) do
         if client == c then
            table.remove(clients, i)
            break
         end
      end
      buffers[c] = nil
      pcall(function() c:close() end)
   end

   local function step(timeout)
      local read_list = { srv }
      for _, c in ipairs(clients) do
         read_list[#read_list + 1] = c
      end

      local ready = socket.select(read_list, nil, timeout or 0.05)
      if not ready then
         return
      end

      for _, sock in ipairs(ready) do
         if sock == srv then
            local client = srv:accept()
            if client then
               client:settimeout(0)
               clients[#clients + 1] = client
               buffers[client] = ""
            end
         else
            local chunk, recv_err, partial = sock:receive(4096)
            local data = chunk or partial
            if data and #data > 0 then
               buffers[sock] = (buffers[sock] or "") .. data
               local msgs, rest = bencode.decode_all(buffers[sock])
               if msgs then
                  buffers[sock] = rest
                  local function send_fn(reply)
                     if opts.debug then
                        io.stderr:write("[jeejah send] id=" .. tostring(reply.id) .. " status=" .. tostring(reply.status and table.concat(reply.status, ",") or "") .. " value=" .. tostring(reply.value) .. " err=" .. tostring(reply.err) .. "\n")
                     end
                     local encoded, enc_err = bencode.encode(reply)
                     if encoded then
                        sock:settimeout(nil)
                        local idx = 1
                        local total = #encoded
                        while idx <= total do
                           local sent, send_err, last = sock:send(encoded:sub(idx))
                           if sent and sent > 0 then
                              idx = idx + sent
                           elseif send_err == "timeout" then
                              if last and last > 0 then
                                 idx = idx + last
                              else
                                 socket.sleep(0.001)
                              end
                           else
                              if opts.debug then
                                 io.stderr:write("[jeejah send err] " .. tostring(send_err) .. "\n")
                              end
                              break
                           end
                        end
                        sock:settimeout(0)
                        if opts.debug then
                           io.stderr:write("[jeejah sent] bytes=" .. tostring(idx - 1) .. "/" .. tostring(total) .. "\n")
                        end
                     elseif opts.debug then
                        io.stderr:write("jeejah encode error: " .. tostring(enc_err) .. "\n")
                     end
                  end
                  for _, msg in ipairs(msgs) do
                     M.handle_message(state, msg, send_fn)
                  end
               else
                  buffers[sock] = ""
               end
            end
            if recv_err == "closed" then
               remove_client(sock)
            end
         end
      end
   end

   local function close()
      for i = #clients, 1, -1 do
         remove_client(clients[i])
      end
      pcall(function() srv:close() end)
      if port_file then
         os.remove(port_file)
      end
   end

   return {
      port = actual_port,
      host = host,
      state = state,
      step = step,
      close = close,
   }
end

function M.start(port, opts)
   local srv, err = M.server(port, opts)
   if not srv then
      return nil, err
   end
   if not (opts and opts.quiet) then
      print(string.format("jeejah nREPL server listening on %s:%d", srv.host, srv.port))
   end
   local ok, run_err = pcall(function()
      while true do
         srv.step(0.05)
      end
   end)
   srv.close()
   if not ok then
      return nil, run_err
   end
   return true
end

return M
