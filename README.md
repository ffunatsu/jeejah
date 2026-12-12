# jeejah

Minimal, portable nREPL server for Lua (5.1 - 5.4) and LuaJIT.

## Features

- Pure Lua protocol & bencode implementation (`jeejah.lua`, `bencode.lua`)
- Built-in `ffi_socket.lua` fallback for LuaJIT (Windows / Linux / macOS) when `luasocket` is not installed
- Supports both **Lua** and **Fennel** evaluation (with per-session `local` persistence via `fennel.repl`)
- Non-blocking `server().step(0)` API for embedding in game loops (e.g. LÖVE / Love2D)

## Usage

### CLI

```sh
# LuaJIT (no external dependencies required)
luajit main.lua --port 7888 -f

# Standard Lua (requires luasocket)
lua main.lua --port 7888 -f
```

Options:
- `--port`, `-p`: Port to listen on (default: `7888`)
- `--host`, `-h`: Host to bind (default: `127.0.0.1`)
- `--fennel`, `-f`: Enable Fennel mode
- `--quiet`, `-q`: Suppress startup message
- `--debug`, `-d`: Print nREPL debug logs to stderr

### Library

```lua
local jeejah = require("jeejah")

-- Blocking
jeejah.start(7888, { fennel = true })
```

### LÖVE (Love2D)

```lua
local jeejah = require("jeejah")
local nrepl

function love.load()
   nrepl = assert(jeejah.server(7888, { fennel = true }))
end

function love.update(dt)
   if nrepl then nrepl.step(0) end
end

function love.quit()
   if nrepl then nrepl.close() end
end
```

## Tests

```sh
lua test.lua
luajit test.lua
```
