// The bundled LuaJIT calls the older Lovely entry point. Rebuild the function
// table from LuaJIT symbols so the new runtime always gets its own ABI layout.
#include "lua.h"
#include "lauxlib.h"
#define lovely_init custos_lovely_init
#include "lovely.h"
#undef lovely_init

void lovely_init(luaL_loadbufferx_ptr load, ...) {
    struct LuaLib api = {
        lua_call, lua_pcall, lua_getfield, lua_setfield, lua_gettop, lua_settop,
        lua_pushvalue, lua_pushcclosure, lua_tolstring, lua_type, lua_pushstring,
        lua_pushnumber, lua_pushboolean, lua_settable, lua_createtable, lua_error,
        luaL_register, luaL_checklstring
    };
    custos_lovely_init(load, api);
}
