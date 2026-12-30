"""Runs a Lua file inside Civ 5's own lua51_Win32.dll (needs a 32-bit Python)."""
import ctypes, sys
dll, script = sys.argv[1], sys.argv[2]
L = ctypes.CDLL(dll)
L.luaL_newstate.restype = ctypes.c_void_p
L.lua_tolstring.restype = ctypes.c_char_p
st = ctypes.c_void_p(L.luaL_newstate())
L.luaL_openlibs(st)
src = "arg = {%s}\n" % ",".join("[==[%s]==]" % a for a in sys.argv[3:])
if L.luaL_loadstring(st, src.encode()) or L.lua_pcall(st, 0, 0, 0): sys.exit("bad args")
if L.luaL_loadfile(st, script.encode()) or L.lua_pcall(st, 0, 0, 0):
    sys.exit("LUA ERROR: " + (L.lua_tolstring(st, -1, None) or b"?").decode("utf-8", "replace"))
