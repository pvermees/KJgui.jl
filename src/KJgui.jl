"""
Graphical user interface for [KJ](https://github.com/pvermees/KJ.jl), the
LA-ICP-MS data reduction package: `run_gui()` opens the dashboard.

The science state lives in a [`Session`](@ref) (`src/model.jl`), which can be
driven without a window; the dashboard (`src/ui/`) is a view of it. The plot
recipes (`sampleplot`, `ratioplot`, `biplot`) work on any `KJ.Sample`.
"""
module KJgui

using GLMakie, Makie, KJ, DataFrames, CSV
using NativeFileDialog_jll: libnfd
using PrecompileTools: @setup_workload, @compile_workload
using Logging: with_logger, NullLogger

include("interferences.jl")
include("model.jl")
include("recipes.jl")
include("ui/widgets.jl")
include("ui/interactions.jl")
include("ui/table.jl")
include("ui/panels.jl")
include("ui/dialogs.jl")
include("ui/interference_dialog.jl")
include("ui/dashboard.jl")

export run_gui, Session, Dashboard, MethodConfig
export sampleplot, sampleplot!, ratioplot, ratioplot!, heatbars, heatbars!, biplot, biplot!

# Compile what the first minutes of a session run: loading, tagging, building
# the dashboard and a fit. Nothing here needs an OpenGL context, so it also
# runs on headless build machines; only `display` would. It uses the test data,
# which app bundles strip after building, so a recompile there skips it.
@setup_workload begin
    data = joinpath(pkgdir(KJgui), "test", "Lu-Hf")
    isdir(data) && @compile_workload begin
        with_logger(NullLogger()) do
            s = Session()
            load!(s, data)
            tag!(s, 1, "BP")
            d = Dashboard(s)
            d.heatbars.shown[] = true
            Makie.update_state_before_display!(d.fig)
            s.fit[] = KJ.process!(s.run[], s.method[]; setGroup = false)
            Makie.update_state_before_display!(d.fig)
        end
    end
end

end
