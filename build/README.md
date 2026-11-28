# Build Directory

The build directory houses Wails v3 configuration, Taskfiles, and platform build assets.

The structure is:

* `config.yml` - Wails v3 application metadata and dev-mode configuration
* `Taskfile.yml` - shared frontend, bindings, and icon generation tasks
* `bin/` - output directory (git-ignored)
* `darwin/` - macOS Taskfile, plists, and app icon (`icons.icns`)
* `linux/` - Linux Taskfile
* `windows/` - Windows Taskfile, icon, manifest, `info.json`, and NSIS installer files

## macOS

- `Info.plist` - production bundle metadata used by `wails task darwin:package`.
- `Info.dev.plist` - development bundle metadata used by `wails dev`.
- `icons.icns` - generated from `build/appicon.png` via `wails task common:generate:icons`.

## Windows

- `icon.ico` - generated from `build/appicon.png` via `wails task common:generate:icons`.
- `info.json` - version and metadata embedded into the executable via `.syso`.
- `wails.exe.manifest` - Windows application manifest.
- `nsis/` - NSIS installer script (`project.nsi`) and Wails macros (`wails_tools.nsh`).