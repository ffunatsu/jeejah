-- Minimal Bencode encoder/decoder for nREPL (Lua 5.1 - 5.4 & LuaJIT compatible)
local M = {}

local function decode_at(str, pos)
   local len = #str
   if pos > len then
      return nil, nil, "incomplete"
   end

   local ch = str:sub(pos, pos)
   if ch == "i" then
      local e_pos = str:find("e", pos + 1, true)
      if not e_pos then
         return nil, nil, "incomplete"
      end
      local num = tonumber(str:sub(pos + 1, e_pos - 1))
      if not num then
         return nil, nil, "invalid integer"
      end
      return num, e_pos + 1
   elseif ch == "l" then
      local list = {}
      local cur = pos + 1
      while true do
         if cur > len then
            return nil, nil, "incomplete"
         end
         if str:sub(cur, cur) == "e" then
            return list, cur + 1
         end
         local val, next_pos, err = decode_at(str, cur)
         if err then
            return nil, nil, err
         end
         list[#list + 1] = val
         cur = next_pos
      end
   elseif ch == "d" then
      local dict = {}
      local cur = pos + 1
      while true do
         if cur > len then
            return nil, nil, "incomplete"
         end
         if str:sub(cur, cur) == "e" then
            return dict, cur + 1
         end
         local key, next_pos, err = decode_at(str, cur)
         if err then
            return nil, nil, err
         end
         local val, val_next, verr = decode_at(str, next_pos)
         if verr then
            return nil, nil, verr
         end
         dict[key] = val
         cur = val_next
      end
   elseif ch:match("%d") then
      local colon = str:find(":", pos, true)
      if not colon then
         return nil, nil, "incomplete"
      end
      local slen = tonumber(str:sub(pos, colon - 1))
      if not slen then
         return nil, nil, "invalid string length"
      end
      local start_pos = colon + 1
      local end_pos = start_pos + slen - 1
      if end_pos > len then
         return nil, nil, "incomplete"
      end
      return str:sub(start_pos, end_pos), end_pos + 1
   else
      return nil, nil, "invalid bencode prefix: " .. ch
   end
end

function M.decode(str)
   local val, next_pos, err = decode_at(str, 1)
   if err then
      return nil, err
   end
   return val, next_pos - 1
end

function M.decode_all(str)
   local results = {}
   local pos = 1
   local len = #str
   while pos <= len do
      local val, next_pos, err = decode_at(str, pos)
      if err == "incomplete" then
         return results, str:sub(pos)
      elseif err then
         return nil, err
      end
      results[#results + 1] = val
      pos = next_pos
   end
   return results, ""
end

local function is_array(t)
   local count = 0
   for k in pairs(t) do
      if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
         return false
      end
      count = count + 1
   end
   return count == #t and count > 0
end

function M.encode(x)
   local t = type(x)
   if t == "string" then
      return #x .. ":" .. x
   elseif t == "number" then
      return "i" .. tostring(math.floor(x)) .. "e"
   elseif t == "boolean" then
      return x and "i1e" or "i0e"
   elseif t == "table" then
      if is_array(x) then
         local parts = { "l" }
         for i = 1, #x do
            local v, err = M.encode(x[i])
            if not v then return nil, err end
            parts[#parts + 1] = v
         end
         parts[#parts + 1] = "e"
         return table.concat(parts)
      else
         local keys = {}
         for k in pairs(x) do
            keys[#keys + 1] = tostring(k)
         end
         table.sort(keys)
         local parts = { "d" }
         for _, k in ipairs(keys) do
            local ek, err1 = M.encode(k)
            if not ek then return nil, err1 end
            local ev, err2 = M.encode(x[k])
            if not ev then return nil, err2 end
            parts[#parts + 1] = ek
            parts[#parts + 1] = ev
         end
         parts[#parts + 1] = "e"
         return table.concat(parts)
      end
   else
      return nil, "cannot bencode type: " .. t
   end
end

return M
