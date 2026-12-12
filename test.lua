-- Minimal unit tests for bencode and jeejah (no luasocket required)
local bencode = require("bencode")
local jeejah = require("jeejah")

local function assert_eq(a, b, msg)
   if a ~= b then
      error(string.format("%s: expected %s, got %s", msg or "assertion failed", tostring(b), tostring(a)))
   end
end

-- 1. bencode roundtrip
local sample = { op = "eval", code = "(+ 1 2)", id = 1 }
local encoded = assert(bencode.encode(sample))
local decoded = assert(bencode.decode(encoded))
assert_eq(decoded.op, "eval", "bencode op")
assert_eq(decoded.code, "(+ 1 2)", "bencode code")
assert_eq(decoded.id, 1, "bencode id")

-- 2. bencode partial / multi-message decode_all
local m1 = bencode.encode({ op = "clone" })
local m2 = bencode.encode({ op = "describe" })
local msgs, rest = bencode.decode_all(m1 .. m2 .. "d2:op4:eval")
assert_eq(#msgs, 2, "decode_all count")
assert_eq(msgs[1].op, "clone", "decode_all msg 1")
assert_eq(msgs[2].op, "describe", "decode_all msg 2")
assert_eq(rest, "d2:op4:eval", "decode_all rest")

-- 3. jeejah protocol handlers
local state = jeejah.new_state({ fennel = true })
local function run_op(msg)
   local replies = {}
   jeejah.handle_message(state, msg, function(r)
      replies[#replies + 1] = r
   end)
   return replies
end

-- clone
local r_clone = run_op({ op = "clone", id = "1" })
assert_eq(#r_clone, 1, "clone replies")
local sid = r_clone[1]["new-session"]
assert(sid ~= nil, "new-session present")
assert_eq(r_clone[1].status[1], "done", "clone done")

-- ls-sessions
local r_ls = run_op({ op = "ls-sessions", id = "2" })
assert_eq(r_ls[1].sessions[1], sid, "ls-sessions")

-- describe
local r_desc = run_op({ op = "describe", id = "3", session = sid })
assert(r_desc[1].ops.eval ~= nil, "describe has eval")
assert(r_desc[1].versions.lua ~= nil, "describe has lua version")

-- eval Lua (with fennel=0 override) + print capture
local r_eval_lua = run_op({ op = "eval", id = "4", session = sid, fennel = 0, code = "print('hi'); return 1 + 2" })
assert_eq(r_eval_lua[1].out, "hi\n", "lua print captured")
assert_eq(r_eval_lua[2].value, "3", "lua eval value")
assert_eq(r_eval_lua[2].status[1], "done", "lua eval done")

-- eval Fennel (if fennel.lua is present)
if state.fennel then
   local r_eval_fnl = run_op({ op = "eval", id = "5", session = sid, code = "(+ 10 20)" })
   assert_eq(r_eval_fnl[1].value, "30", "fennel eval value")

   run_op({ op = "eval", id = "5b", session = sid, code = "(local a 42)" })
   local r_local = run_op({ op = "eval", id = "5c", session = sid, code = "a" })
   assert_eq(r_local[1].value, "42", "fennel local persists across eval")
end

-- eval error
local r_err = run_op({ op = "eval", id = "6", session = sid, fennel = 0, code = "error('boom')" })
assert_eq(r_err[1].status[1], "eval-error", "eval-error status")

-- close
local r_close = run_op({ op = "close", id = "7", session = sid })
assert_eq(r_close[1].status[1], "done", "close done")

print("ALL TESTS PASSED (" .. _VERSION .. ")")
