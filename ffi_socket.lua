-- Minimal LuaJIT FFI TCP socket implementation (Windows / Linux / macOS)
local ffi = require("ffi")

local is_win = (ffi.os == "Windows")
local is_mac = (ffi.os == "OSX")

local plat = {}

if is_win then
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

   local FIONBIO = -2147195266 -- 0x8004667e
   local WSAEWOULDBLOCK = 10035

   plat.lib = ws2
   plat.INVALID_SOCKET = ffi.cast("SOCKET", -1)
   plat.SOL_SOCKET = 0xffff
   plat.SO_REUSEADDR = 4
   plat.last_error = function() return ws2.WSAGetLastError() end
   plat.is_wouldblock = function() return ws2.WSAGetLastError() == WSAEWOULDBLOCK end
   plat.close = function(fd) ws2.closesocket(fd) end
   plat.sleep = function(sec) kernel32.Sleep(math.floor((sec or 0) * 1000)) end
   plat.set_nonblocking = function(fd, nb)
      local mode = ffi.new("uint32_t[1]", nb and 1 or 0)
      ws2.ioctlsocket(fd, FIONBIO, mode)
   end
   plat.select = function(read_list, timeout)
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
      if ws2.select(0, fds, nil, nil, tv) <= 0 then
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
else
   assert(ffi.os == "Linux" or is_mac, "ffi_socket: unsupported OS " .. ffi.os)
   if is_mac then
      ffi.cdef[[
      typedef struct {
         uint8_t sin_len;
         uint8_t sin_family;
         uint16_t sin_port;
         uint32_t sin_addr;
         char sin_zero[8];
      } sockaddr_in;
      ]]
   else
      ffi.cdef[[
      typedef struct {
         uint16_t sin_family;
         uint16_t sin_port;
         uint32_t sin_addr;
         char sin_zero[8];
      } sockaddr_in;
      ]]
   end

   ffi.cdef[[
   typedef int SOCKET;
   typedef struct {
      long tv_sec;
      long tv_usec;
   } timeval;
   struct pollfd {
      int fd;
      short events;
      short revents;
   };

   SOCKET socket(int af, int type, int protocol);
   int close(SOCKET fd);
   int bind(SOCKET s, const sockaddr_in *name, uint32_t namelen);
   int listen(SOCKET s, int backlog);
   SOCKET accept(SOCKET s, sockaddr_in *addr, uint32_t *addrlen);
   int getsockname(SOCKET s, sockaddr_in *name, uint32_t *addrlen);
   int setsockopt(SOCKET s, int level, int optname, const void *optval, uint32_t optlen);
   int fcntl(int fd, int cmd, ...);
   long recv(SOCKET s, void *buf, size_t len, int flags);
   long send(SOCKET s, const void *buf, size_t len, int flags);
   int poll(struct pollfd *fds, unsigned long nfds, int timeout);
   uint32_t inet_addr(const char *cp);
   uint16_t htons(uint16_t hostshort);
   uint16_t ntohs(uint16_t netshort);
   int usleep(uint32_t usec);
   ]]

   local C = ffi.C
   local F_GETFL, F_SETFL = 3, 4
   local O_NONBLOCK = is_mac and 0x0004 or 0x0800
   local EAGAIN = is_mac and 35 or 11
   local EWOULDBLOCK = is_mac and 35 or 11
   local POLLIN = 0x0001

   plat.lib = C
   plat.INVALID_SOCKET = -1
   plat.SOL_SOCKET = is_mac and 0xffff or 1
   plat.SO_REUSEADDR = is_mac and 0x0004 or 2
   plat.last_error = function() return ffi.errno() end
   plat.is_wouldblock = function()
      local e = ffi.errno()
      return e == EAGAIN or e == EWOULDBLOCK
   end
   plat.close = function(fd) C.close(fd) end
   plat.sleep = function(sec) C.usleep(math.floor((sec or 0) * 1000000)) end
   plat.set_nonblocking = function(fd, nb)
      local flags = C.fcntl(fd, F_GETFL, 0)
      if flags < 0 then return end
      if nb then
         flags = bit.bor(flags, O_NONBLOCK)
      else
         flags = bit.band(flags, bit.bnot(O_NONBLOCK))
      end
      C.fcntl(fd, F_SETFL, ffi.cast("int", flags))
   end
   plat.select = function(read_list, timeout)
      local n = #read_list
      local pfds = ffi.new("struct pollfd[?]", n)
      for i = 1, n do
         pfds[i - 1].fd = read_list[i]._fd
         pfds[i - 1].events = POLLIN
         pfds[i - 1].revents = 0
      end
      local ms = timeout and math.floor(timeout * 1000) or -1
      if C.poll(pfds, n, ms) <= 0 then
         return {}
      end
      local ready = {}
      for i = 1, n do
         if bit.band(pfds[i - 1].revents, POLLIN) ~= 0 then
            ready[#ready + 1] = read_list[i]
         end
      end
      return ready
   end
end

local AF_INET = 2
local SOCK_STREAM = 1
local IPPROTO_TCP = 6
local lib = plat.lib

local M = {}

local function wrap_client(fd)
   local closed = false
   local obj = { _fd = fd }

   function obj:settimeout(t)
      if not closed then
         plat.set_nonblocking(fd, t == 0)
      end
   end

   function obj:receive(size)
      if closed then return nil, "closed" end
      size = size or 4096
      local buf = ffi.new("char[?]", size)
      local n = tonumber(lib.recv(fd, buf, size, 0))
      if n > 0 then
         return ffi.string(buf, n)
      elseif n == 0 then
         return nil, "closed"
      elseif plat.is_wouldblock() then
         return nil, "timeout", ""
      end
      return nil, "closed"
   end

   function obj:send(data)
      if closed then return nil, "closed" end
      local len = #data
      if len == 0 then return 0 end
      local n = tonumber(lib.send(fd, data, len, 0))
      if n >= 0 then
         return n
      elseif plat.is_wouldblock() then
         return nil, "timeout", 0
      end
      return nil, "closed"
   end

   function obj:close()
      if not closed then
         closed = true
         plat.close(fd)
      end
   end

   return obj
end

function M.bind(host, port)
   local fd = lib.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
   if fd == plat.INVALID_SOCKET then
      return nil, "socket failed: " .. tostring(plat.last_error())
   end

   local reuse = ffi.new("int[1]", 1)
   lib.setsockopt(fd, plat.SOL_SOCKET, plat.SO_REUSEADDR, ffi.cast("const char*", reuse), 4)

   local addr = ffi.new("sockaddr_in")
   addr.sin_family = AF_INET
   addr.sin_port = lib.htons(port)
   addr.sin_addr = lib.inet_addr(host == "*" and "0.0.0.0" or host)

   if lib.bind(fd, addr, ffi.sizeof(addr)) ~= 0 then
      local err = plat.last_error()
      plat.close(fd)
      return nil, "bind failed: " .. tostring(err)
   end

   if lib.listen(fd, 16) ~= 0 then
      local err = plat.last_error()
      plat.close(fd)
      return nil, "listen failed: " .. tostring(err)
   end

   local srv = { _fd = fd }

   function srv:settimeout(t)
      plat.set_nonblocking(fd, t == 0)
   end

   function srv:getsockname()
      local sa = ffi.new("sockaddr_in")
      local slen = ffi.new(is_win and "int[1]" or "uint32_t[1]", ffi.sizeof(sa))
      lib.getsockname(fd, sa, slen)
      return host, lib.ntohs(sa.sin_port)
   end

   function srv:accept()
      local cfd = lib.accept(fd, nil, nil)
      if cfd == plat.INVALID_SOCKET then
         return nil
      end
      return wrap_client(cfd)
   end

   function srv:close()
      plat.close(fd)
   end

   return srv
end

function M.select(read_list, _, timeout)
   if not read_list or #read_list == 0 then
      if timeout and timeout > 0 then
         plat.sleep(timeout)
      end
      return {}
   end
   return plat.select(read_list, timeout)
end

function M.sleep(sec)
   plat.sleep(sec)
end

return M
