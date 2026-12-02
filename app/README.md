# KJgui desktop app

Prebuilt KJgui bundles for people who don't use Julia: one download that
contains Julia and a system image with KJ, KJgui and everything they load,
compiled by running the app on test data. Nothing else needs to be installed,
there is nothing to compile on first start, and the folder can live anywhere
(no admin rights needed).

Each bundle is a download of about 700 MB (2.5 GB unpacked). Bundles are
published for

| Platform              | Release asset                    |
|-----------------------|----------------------------------|
| Linux x86_64          | `kjgui-linux-x86_64.tar.gz`      |
| Linux ARM64           | `kjgui-linux-aarch64.tar.gz`     |
| macOS Apple silicon   | `kjgui-macos-aarch64.tar.gz`     |
| macOS Intel           | `kjgui-macos-x86_64.tar.gz`      |
| Windows x86_64        | `kjgui-windows-x86_64.tar.gz`    |

KJgui draws with OpenGL, so it needs a graphics driver with OpenGL 3.3 or newer
(any GPU from the last decade).

## Install

> No release has been published yet, so the installers below have nothing to
> download. Until the first `v*` release, run KJgui from a clone as described in
> the [main README](../README.md#try-it-out), or build a bundle yourself
> ([Building the bundles](#building-the-bundles)).

**Linux and macOS**, in a terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/pvermees/KJgui.jl/main/install.sh | sh
```

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/pvermees/KJgui.jl/main/install.ps1 | iex
```

The installer downloads the bundle for your machine from the
[latest release](https://github.com/pvermees/KJgui.jl/releases/latest), puts a
`kjgui` command on your PATH and starts the app. On Linux it also adds KJgui to
the application menu, on Windows to the Start Menu. Run the same command again
to update; it does nothing when you already have the latest release.

| | Linux | macOS | Windows |
|---|---|---|---|
| App | `~/.local/share/KJgui-app` | `~/Library/Application Support/KJgui-app` | `%LOCALAPPDATA%\KJgui-app` |
| Command | `~/.local/bin/kjgui` | `~/.local/bin/kjgui` | `%LOCALAPPDATA%\KJgui-bin\kjgui.cmd` |
| Julia depot cache | `~/.local/share/KJgui` | `~/Library/Application Support/KJgui` | `%LOCALAPPDATA%\KJgui` |

Installer options: `--no-run` (install only), `--force` (reinstall), `--uninstall`
(removes the app and the command, keeps the depot cache); pass them as
`curl … | sh -s -- --uninstall`. On Windows set `$env:KJGUI_NORUN=1`,
`$env:KJGUI_FORCE=1` or `$env:KJGUI_UNINSTALL=1` before the `irm … | iex` line.
`KJGUI_RELEASE=v0.9.0` installs a specific release instead of the latest.

### Without the installer

Download the archive for your platform from the releases page, extract it
anywhere and run `bin/kjgui` (Windows: `bin\kjgui.bat`) inside it. On macOS,
clear the download quarantine first, or Gatekeeper refuses to start the
unsigned Julia inside:

```sh
xattr -dr com.apple.quarantine kjgui-*/
```

## Use

```
kjgui [DATA_FOLDER] [--format=Agilent|ThermoFisher|FIN2]
```

opens the dashboard, on `DATA_FOLDER` if given (otherwise pick one with
**Load data folder...**), and returns when you close the window. `kjgui --version`
prints the versions of KJgui, KJ, Makie and Julia in the bundle, `kjgui --help`
lists the options.

## Building the bundles

The app is the Julia package `KJguiApp` in this folder (`src/KJguiApp.jl`,
whose `main` is the entry point). Its `Project.toml` pins what goes into the
bundle: KJgui from this checkout (`[sources] KJgui = {path = ".."}`), KJ from
its `main` branch and Makie/GLMakie/ComputePipeline from the Makie
`sd/breaking-gui` branch. `Manifest.toml` is committed, so a bundle contains
exactly the resolved versions. `LocalPreferences.toml` holds the
[AppBundler](https://github.com/SimonDanisch/AppBundler.jl) settings (app name,
system image, stripping), `meta/Project.toml` the AppBundler build
environment, and `meta/tarball/` the launchers (AppBundler's, plus
`--threads=auto`).

AppBundler compiles `KJguiApp` and everything it loads into one system image.
One file instead of a pkgimage per package matters on Windows, which checks
every new DLL the first time it is loaded: with ~350 pkgimages that took about
9 minutes on the first start. Loading `KJguiApp` while the image is built runs
its precompile workload, which opens the dashboard on `test/Lu-Hf`, draws it,
fits and draws the fit. Drawing needs OpenGL, so build under Xvfb on a headless
Linux machine; without an OpenGL context (GitHub's macOS runners) the workload
skips drawing, and the first frames compile at every start.

Compiling the system image takes about 24 GB of memory. CI adds swap on the
Linux and Windows runners, and builds the macOS bundles with a pkgimage per
package instead (`-D 'juliaimg_sysimg = []'`, passed on to AppBundler). On
Windows without long paths enabled, point `TMP`/`TEMP` at a short folder:
some artifacts nest deep enough to pass 260 characters in the staging folder.

To build the bundle for the machine you are on (Julia 1.12, from the repository
root; on a headless Linux machine run the build under `xvfb-run`, otherwise
GLMakie skips the rendering part of its precompile workload):

```sh
julia --project=app/meta -e 'using Pkg; Pkg.instantiate(); Pkg.build()'
julia --project=app/meta app/meta/build.jl --target-bundle=tarball
```

The bundle lands in `app/build/out/kjgui-<version>-<arch>.tar.gz`; test it with
`KJGUI_TARBALL=app/build/out/kjgui-….tar.gz sh install.sh` (or
`$env:KJGUI_TARBALL=…; .\install.ps1`). `build.jl` first copies the files git
would commit into `app/build/source` and bundles from there, because
AppBundler copies the `path = ".."` dependency, i.e. this whole repository,
verbatim. AppBundler stages the bundle (about 2.5 GB unpacked) under `TMPDIR`.

Keep the app environment in step with KJgui:

- After changing KJgui's `[deps]`, or to pick up new commits of the KJ or
  Makie branches, re-resolve and commit the manifest:
  `julia --project=app -e 'using Pkg; Pkg.update()'` (or `Pkg.resolve()` to
  only follow KJgui's dependencies).
- The bundle is named after `version` in `app/Project.toml`; bump it with
  KJgui's version.

## CI and releases

`.github/workflows/build-app.yml` builds all five bundles natively on GitHub's
runners (on pushes to `main`, on `v*` tags, on pull requests that touch the app
and on demand), then installs each one with `install.sh`/`install.ps1` into a
fresh home directory and checks that it starts (`kjgui --version`) and that every
package comes from the system image (`julia --compiled-modules=strict`). On
Linux and Windows it also opens the dashboard on `test/Lu-Hf` with Mesa's
software OpenGL and renders a frame (`kjgui --smoke`). macOS bundles are ad-hoc re-signed first
(`.github/scripts/macos-fix-bundle.sh`); without that macOS kills the bundled
Julia at launch.

Bundles from branch builds are kept as workflow artifacts for 14 days. Pushing
a tag `v*` creates the GitHub release and attaches the bundles under the
version-free names above, which is what the installers download.
