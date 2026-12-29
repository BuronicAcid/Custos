// Compiled into the pinned liblovely cdylib. This is an explicit Lua module,
// opened by Custos' own bootstrap in the bundled LÖVE process.
use libloading::Library;
use lovely_core::sys;
use std::ffi::c_int;
use std::io::Write as _;

static LUA_MODULE: OnceCell<Library> = OnceCell::new();
static ACTIVE_INSTANCE: OnceCell<std::fs::File> = OnceCell::new();

unsafe extern "C" fn append_log(state: *mut LuaState) -> c_int {
    let mut len = 0;
    let message = sys::lua_tolstring(state, 1, &mut len);
    if !message.is_null() {
        if let Some(path) = std::env::var_os("CUSTOS_RUN_LOG") {
            if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
                let bytes = std::slice::from_raw_parts(message.cast::<u8>(), len);
                let _ = file.write_all(bytes).and_then(|_| file.write_all(b"\n"));
            }
        }
    }
    0
}

// Use native OS paths even when a Windows profile name cannot be represented
// by the ANSI code page used by LuaJIT's io.open.
unsafe extern "C" fn signal_game(state: *mut LuaState) -> c_int {
    if let Some(marker) = std::env::var_os("CUSTOS_RUNNING") {
        if sys::lua_gettop(state) > 0 {
            let _ = std::fs::write(marker, b"1");
        } else {
            let _ = std::fs::remove_file(marker);
        }
    }
    0
}

unsafe extern "C" fn compile_script(state: *mut LuaState) -> c_int {
    let mut len = 0;
    let source = sys::lua_tolstring(state, 1, &mut len);
    let name = sys::lua_tolstring(state, 2, std::ptr::null_mut());
    if source.is_null() || name.is_null() {
        sys::lua_pushboolean(state, 0);
        return 1;
    }
    if lovely_apply_patches(state, source.cast(), len, name.cast(), std::ptr::null()) == 0 {
        1
    } else {
        // Return false and the diagnostic instead of longjmp across Rust.
        sys::lua_pushboolean(state, 0);
        sys::lua_pushvalue(state, -2);
        2
    }
}

#[no_mangle]
unsafe extern "C" fn luaopen_custos(state: *mut LuaState) -> c_int {
    let module = LUA_MODULE.get_or_init(|| {
        let path = std::env::var_os("CUSTOS_LUA").expect("missing bundled Lua runtime");
        Library::new(path).expect("cannot open bundled Lua runtime")
    });
    let load = *module.get::<LoadBufferX>(b"luaL_loadbufferx").unwrap();
    // Hold the same lock as the Rust library for the entire game process.
    // A second launcher cannot clone or delete a live save.
    let lock = ACTIVE_INSTANCE.get_or_try_init(|| -> std::io::Result<_> {
        let save = std::env::var_os("CUSTOS_SAVE").ok_or(std::io::ErrorKind::NotFound)?;
        let dir = std::path::Path::new(&save)
            .parent()
            .ok_or(std::io::ErrorKind::NotFound)?;
        let file = std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(dir.join(".active"))?;
        file.try_lock().map_err(std::io::Error::from)?;
        Ok(file)
    });
    if lock.is_err() {
        return 0;
    }
    custos_lovely_init(load, LuaLib::from_library(module));
    sys::lua_pushcclosure(state, compile_script, 0);
    sys::lua_pushcclosure(state, signal_game, 0);
    sys::lua_pushcclosure(state, append_log, 0);
    3
}
