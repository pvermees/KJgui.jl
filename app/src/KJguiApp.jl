"""
    KJguiApp

Desktop entry point for KJgui. AppBundler packages this project into the
relocatable KJgui bundles (see `app/README.md`); their launcher runs
`julia --eval="using KJguiApp" -- args…`, after which Julia calls [`main`](@ref).

From a checkout, the same entry point is `julia --project=app -m KJguiApp [args…]`.
"""
module KJguiApp

using KJgui
import KJ
import Makie
import GLMakie
using PrecompileTools: @setup_workload, @compile_workload

# AppBundler's launcher starts the app as `julia --eval="using KJguiApp" -- args…`:
# Julia invokes `Main.main` after the eval, and `main` only ends up bound in
# Main if we export it.
export main

const USAGE = """
Usage: kjgui [DATA_FOLDER] [--format=NAME]

Opens the KJgui dashboard, optionally on a folder of LA-ICP-MS data files,
and returns when its window is closed.

Options:
  --format=NAME   instrument file layout of DATA_FOLDER: Agilent (default),
                  ThermoFisher or FIN2; the dashboard can change it later
  --smoke         build the dashboard, render one frame and exit (for CI)
  --version       print the KJgui, KJ, Makie and Julia versions and exit
  -h, --help      show this help
"""

versions() = string("KJgui ", pkgversion(KJgui), " (KJ ", pkgversion(KJ),
    ", Makie ", pkgversion(Makie), ", GLMakie ", pkgversion(GLMakie),
    ", Julia ", VERSION, ")")

# Build the dashboard and render one frame, without waiting for a user.
function smoke(path, format)
    gui = KJgui.run_gui(; path, format)
    # A folder that fails to load only shows up in the status line; fail here.
    analyses = length(gui.session.run[])
    if !isnothing(path) && analyses == 0
        println(stderr, "smoke test: no analyses loaded from $path: ",
            gui.session.status[].message)
        return 1
    end
    img = Makie.colorbuffer(gui.fig)
    println("KJgui smoke test OK: rendered a $(size(img, 2))x$(size(img, 1)) frame",
        " with $analyses analyses loaded")
    close(gui.screen)
    return 0
end

function (@main)(args)
    path = nothing
    format = "Agilent"
    smoke_test = false
    for arg in args
        if arg in ("-h", "--help")
            print(USAGE)
            return 0
        elseif arg == "--version"
            println(versions())
            return 0
        elseif arg == "--smoke"
            smoke_test = true
        elseif startswith(arg, "--format=")
            format = String(split(arg, '='; limit = 2)[2])
        elseif startswith(arg, "-") || !isnothing(path)
            println(stderr, "Unexpected argument: $arg\n")
            print(stderr, USAGE)
            return 1
        else
            path = abspath(expanduser(arg))
        end
    end
    if !isnothing(path) && !isdir(path)
        println(stderr, "Not a folder: $path")
        return 1
    end
    smoke_test && return smoke(path, format)
    gui = KJgui.run_gui(; path, format)
    wait(gui.screen)
    return 0
end

# Type-infer the entry point. This compiles code without running it, so it
# never opens a window or needs an OpenGL context.
precompile(main, (Vector{String},))

# Run what a start runs, so the bundle's system image holds its compiled code:
# open the empty dashboard (as from the Start Menu), draw it, load a data
# folder, draw it, fit and draw the fit. Drawing
# needs an OpenGL context; on a build machine without one (GitHub's macOS
# runners) only KJgui's own workload, which never draws, gets compiled. The
# window stays hidden: `visible` is a runtime value, so the same code runs.
#
# AppBundler runs this when it precompiles KJguiApp, and the system image is
# compiled from that cache. Should it ever run in the process that writes the
# image, every global it leaves behind would end up in the image: close all
# screens and empty Makie's caches (fonts, texture atlases) at the end.
@setup_workload begin
    data = joinpath(pkgdir(KJgui), "test", "Lu-Hf")
    @compile_workload begin
        if isdir(data) && !isnothing(GLMakie.precompile_screen())
            gui = KJgui.run_gui(; display = false)
            gui.screen = display(gui.fig; visible = false)
            Makie.colorbuffer(gui.fig)
            KJgui.load!(gui.session, data)
            Makie.colorbuffer(gui.fig)
            KJgui.tag!(gui.session, 1, "BP")
            wait(KJgui.process!(gui.session))
            Makie.colorbuffer(gui.fig)
            close(gui.screen)
        end
        GLMakie.closeall()
        Makie.cleanup_globals()
    end
end

end
