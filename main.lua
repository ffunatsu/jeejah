-- CLI entrypoint for jeejah nREPL server
local jeejah = require("jeejah")

local port = 7888
local host = "127.0.0.1"
local use_fennel = false
local quiet = false
local debug = false

local i = 1
while i <= #arg do
   local a = arg[i]
   if a == "--port" or a == "-p" then
      i = i + 1
      port = tonumber(arg[i]) or port
   elseif a == "--host" or a == "-h" then
      i = i + 1
      host = arg[i] or host
   elseif a == "--fennel" or a == "-f" then
      use_fennel = true
   elseif a == "--quiet" or a == "-q" then
      quiet = true
   elseif a == "--debug" or a == "-d" then
      debug = true
   end
   i = i + 1
end

local ok, err = jeejah.start(port, {
   host = host,
   fennel = use_fennel,
   quiet = quiet,
   debug = debug,
})

if not ok then
   io.stderr:write("jeejah error: " .. tostring(err) .. "\n")
   os.exit(1)
end
