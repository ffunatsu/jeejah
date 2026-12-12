-- Minimal LuaJIT FFI TCP socket implementation (Windows ws2_32)
local ffi = require("ffi")
local bit = require("bit")

assert(ffi.os == "Windows", "ffi_socket currently supports Windows only")

ffi.cdef[[
typedef uintptr_t SOCKET;
typedef struct {
   uint16_t wVersion;
   uint16_t wHighVersion;
   char szDescription[257];
   char szSystemStatus[129];
   uint16_t iMaxSockets;
   uint16_t iMaxUdpDg;
   char *lpVendorInfo;
} WSADATA;

typedef struct {
   uint16_t sin_family;
   uint16_t sin_port;
   uint32_t sin_addr;
   char sin_zero[8];
} sockaddr_in;

typedef struct {
   uint32_t fd_count;
   SOCKET fd_array[64];
} fd_set;

typedef struct {
   long tv_sec;
   long tv_usec;
} timeval;

int WSAStartup(uint16_t wVersionRequested, WSADATA *lpWSAData);
SOCKET socket(int af, int type, int protocol);
int closesocket(SOCKET s);
int bind(SOCKET s, const sockaddr_in *name, int namelen);
int listen(SOCKET s, int backlog);
SOCKET accept(SOCKET s, sockaddr_in *addr, int *addrlen);
int getsockname(SOCKET s, sockaddr_in *name, int *namelen);
int setsockopt(SOCKET s, int level, int optname, const char *optval, int optlen);
int ioctlsocket(SOCKET s, long cmd, uint32_t *argp);
int recv(SOCKET s, char *buf, int len, int flags);
int send(SOCKET s, const char *buf, int len, int flags);
int select(int nfds, fd_set *readfds, fd_set *writefds, fd_set *exceptfds, const timeval *timeout);
int WSAGetLastError(void);
uint32_t inet_addr(const char *cp);
uint16_t htons(uint16_t hostshort);
uint16_t ntohs(uint16_t netshort);
void Sleep(uint32_t dwMilliseconds);
]]

local ws2 = ffi.load("ws2_32")
local kernel32 = ffi.load("kernel32")

local wsa_data = ffi.new("WSADATA")
local wsa_err = ws2.WSAStartup(0x0202, wsa_data)
if wsa_err ~= 0 then
   error("WSAStartup failed: " .. tostring(wsa_err))
end

local AF_INET = 2
local SOCK_STREAM = 1
local IPPROTO_TCP = 6
local SOL_SOCKET = 0xffff
local SO_REUSEADDR = 4
local FIONBIO = -2147195266 -- 0x8004667e as signed 32-bit
local WSAEWOULDBLOCK = 10035
local INVALID_SOCKET = ffi.cast("SOCKET", -1)

local M = {}

local function set_nonblocking(fd, nb)
   local mode = ffi.new("uint32_t[1]", nb and 1 or 0)
   ws2.ioctlsocket(fd, FIONBIO, mode)
end

local function wrap_client(fd)
   local closed = false
   local obj = { _fd = fd }

   function obj:settimeout(t)
      if closed then return end
      set_nonblocking(fd, t == 0)
   end

   function obj:receive(size)
      if closed then return nil, "closed" end
      size = size or 4096
      local buf = ffi.new("char[?]", size)
      local n = ws2.recv(fd, buf, size, 0)
      if n > 0 then
         return ffi.string(buf, n)
      elseif n == 0 then
         return nil, "closed"
      else
         local err = ws2.WSAGetLastError()
         if err == WSAEWOULDBLOCK then
            return nil, "timeout", ""
         end
         return nil, "closed"
      end
   end

   function obj:send(data)
      if closed then return nil, "closed" end
      local len = #data
      if len == 0 then return 0 end
      local n = ws2.send(fd, data, len, 0)
      if n >= 0 then
         return n
      else
         local err = ws2.WSAGetLastError()
         if err == WSAEWOULDBLOCK then
            return nil, "timeout", 0
         end
         return nil, "closed"
      end
   end

   function obj:close()
      if not closed then
         closed = true
         ws2.closesocket(fd)
      end
   end

   return obj
end

function M.bind(host, port)
   local fd = ws2.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
   if fd == INVALID_SOCKET then
      return nil, "socket failed: " .. tostring(ws2.WSAGetLastError())
   end

   local reuse = ffi.new("int[1]", 1)
   ws2.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, ffi.cast("const char*", reuse), 4)

   local addr = ffi.new("sockaddr_in")
   addr.sin_family = AF_INET
   addr.sin_port = ws2.htons(port)
   addr.sin_addr = ws2.inet_addr(host == "*" and "0.0.0.0" or host)

   if ws2.bind(fd, addr, ffi.sizeof(addr)) ~= 0 then
      local err = ws2.WSAGetLastError()
      ws2.closesocket(fd)
      return nil, "bind failed: " .. tostring(err)
   end

   if ws2.listen(fd, 16) ~= 0 then
      local err = ws2.WSAGetLastError()
      ws2.closesocket(fd)
      return nil, "listen failed: " .. tostring(err)
   end

   local srv = { _fd = fd }

   function srv:settimeout(t)
      set_nonblocking(fd, t == 0)
   end

   function srv:getsockname()
      local sa = ffi.new("sockaddr_in")
      local slen = ffi.new("int[1]", ffi.sizeof(sa))
      ws2.getsockname(fd, sa, slen)
      return host, ws2.ntohs(sa.sin_port)
   end

   function srv:accept()
      local cfd = ws2.accept(fd, nil, nil)
      if cfd == INVALID_SOCKET then
         return nil
      end
      return wrap_client(cfd)
   end

   function srv:close()
      ws2.closesocket(fd)
   end

   return srv
end

function M.select(read_list, _, timeout)
   if not read_list or #read_list == 0 then
      if timeout and timeout > 0 then
         kernel32.Sleep(math.floor(timeout * 1000))
      end
      return {}
   end

   local fds = ffi.new("fd_set")
   local count = math.min(#read_list, 64)
   fds.fd_count = count
   for i = 1, count do
      fds.fd_array[i - 1] = read_list[i]._fd
   end

   local tv = nil
   if timeout then
      tv = ffi.new("timeval")
      tv.tv_sec = math.floor(timeout)
      tv.tv_usec = math.floor((timeout - tv.tv_sec) * 1000000)
   end

   local res = ws2.select(0, fds, nil, nil, tv)
   if res <= 0 then
      return {}
   end

   local ready = {}
   for i = 0, fds.fd_count - 1 do
      local rfd = fds.fd_array[i]
      for _, obj in ipairs(read_list) do
         if obj._fd == rfd then
            ready[#ready + 1] = obj
            break
         end
      end
   end
   return ready
end

function M.sleep(sec)
   kernel32.Sleep(math.floor((sec or 0) * 1000))
end

return M
