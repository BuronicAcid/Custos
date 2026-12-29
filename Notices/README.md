# Custos 0.5.0 · Third-party software

Custos is an independent launcher. Balatro, the user's Steam content, and downloaded community mods are separate from the launcher.

The [source distribution](https://github.com/BuronicAcid/Custos/tree/v0.5.0) includes the Rust core, host interfaces and build recipes. Use Cargo.lock and the pinned sources below to rebuild the native components. The runtime changes to LÖVE and Lovely are Custos adaptations. See the runtime directory, scripts/build.py, scripts/mobile_lovely.py and scripts/portable.py.

## Runtime

- [LÖVE](https://love2d.org/) and its dependencies. The Apple hosts use [lmm-love](https://github.com/WilsontheWolf/lmm-love/tree/01af71f2f4c33dd08533296d7a66dce0ab520b52) with local save, lifecycle and launch patches. Their notice is LOVE.txt. Windows uses the [11.5 x64 release](https://github.com/love2d/love/releases/tag/11.5) with the upstream license in Runtime/license.txt. Android uses [love-android 11.5a](https://github.com/love2d/love-android/tree/55feb38fa144f4734c26742389f279fb07d955c0) with its [pinned LÖVE revision](https://github.com/love2d/love/tree/6eb8d546736d5915a8b5af30b2cf33456dfdcb1a), a private game path and current NDK compatibility patches. See LOVE-Android.txt in that build.
- [Lovely](https://github.com/ethangreen-dev/lovely-injector/tree/85d4f0426021aea6ceaaa1d6503ba775e9ef54b3) 0.10.0. macOS uses the upstream Apple Silicon binary. Other builds use the explicit in-process bridge in runtime. See Lovely.txt.
- [Steamodded](https://github.com/Steamodded/smods/tree/af0fdb1eb2c9e191262c128bc88bbc4da991e12d) and [Silk Touch](https://github.com/HuyTheKiller/SilkTouch/tree/a8fbd9c9c9abe16e4aea0f83e04f0d837ff4a333) are separate mods. The corresponding Lua sources and GPLv3 license files are included in Presets. Silk Touch ships on mobile only.
- The unmodified [steamwire 0.3.1](https://crates.io/crates/steamwire/0.3.1) crate is covered by LGPL 2.1. See steamwire.txt and steamwire-LICENSE.txt. To relink with a modified compatible version, set a Cargo path override for steamwire in the workspace and rebuild the host using the repository instructions. Source and version identifiers for the other Rust components are in Rust.txt.

## Native interfaces

- Windows includes .NET 10, Windows App SDK 1.8 and QRCoder 1.10.0. See the Windows subdirectory in the Windows package.
- Android uses Kotlin, AndroidX, Compose Material 3 and ZXing Core. Android HTTPS support uses OpenSSL. See the Android subdirectory in the Android package.

## Catalogs

The optional catalog queries the [Balatro Mod Index mirror](https://github.com/frostice482/balatro-mod-index-tiny), [BMI thumbnails](https://github.com/kasimeka/balatro-mod-index), [Thunderstore](https://thunderstore.io/c/balatro/) and [Balatro Mod Ledger](https://github.com/Cheesy-Brik/BaltroModsLedger). Entries link back to their project or package page. The respective authors retain rights to their icons, metadata and mods.
