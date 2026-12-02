# GUI walkthroughs: click through the dashboard as a user does, with synthetic
# mouse and keyboard events through Makie's real event routing (driver.jl),
# checking the session after every step. The file dialogs are scripted
# (`ScriptedDialogs`); everything else is clicked, picked, typed or dragged.
#
# Part of KJgui's tests (test/runtests.jl), and runnable on its own, also with
# an installed app bundle's Julia:
#
#     julia --threads=auto test/gui/walkthrough.jl [FOLDER=STANDARD ...]
#
# Without arguments it walks through KJgui's Lu-Hf test data; each
# FOLDER=STANDARD adds a walkthrough of another data folder, tagging the
# analyses whose name starts with STANDARD as that reference material, e.g.
# `data_grt=BP`.

module KJguiWalkthrough

using Test
include("driver.jl")

export walkthrough_luhf, walkthrough_folder

"""
    run_steps(gui, steps) -> Bool

Play each `name => (events, check)` of `steps` as testset `name`, then run
`check()`. A step fails on any error logged on the way (Makie logs errors in
event callbacks instead of throwing them), and the first failing step ends the
walkthrough: the steps after it would only report its consequences.
"""
function run_steps(gui, steps)
    for (name, (events, check)) in steps
        ts = @testset "$name" begin
            @test errors(interaction_play(gui, events)) == LogEntry[]
            check()
        end
        any(r -> r isa Test.Fail || r isa Test.Error, ts.results) && return false
    end
    return true
end

"Time (s) of row `i` of the analysis on screen."
time_of(gui, i) = Float64(gui.session.sample[].dat[i, 1])

"Click the sidebar button `key` (`:load`, `:method`, `:process`, …)."
sidebar(gui, key; kwargs...) = click(() -> center(gui.buttons[key]); kwargs...)

"Pixel position of the isochron plot's rightmost finite point."
rightmost_isochron_point(gui) = () -> begin
    rightmost = argmax(p -> isfinite(p[1]) ? p[1] : -Inf, gui.biplot.plot.points[])
    pixel(gui.biplot.ax, rightmost...)
end

"""
    walkthrough_luhf(data; again = data)

The tour of KJgui's walkthrough video through `data` (KJgui's Lu-Hf test data),
from an empty dashboard to an exported fit, then Clear and loading `again`.
Every dialog of the sidebar is opened and used.
"""
function walkthrough_luhf(data; again = data)
    csv = joinpath(mktempdir(), "results.csv")
    gui = open_dashboard(; dialogs = ScriptedDialogs(folders = [data, again], saves = [csv]))
    @testset "Lu-Hf walkthrough" begin
        run_steps(gui, luhf_steps(gui, csv))
    end
    close_dashboard(gui)
    return
end

"""
    luhf_steps(gui, csv) -> Vector{Pair{String, Tuple}}

The steps of [`walkthrough_luhf`](@ref), for a dashboard whose dialogs answer
with the Lu-Hf folder twice and `csv` as the export path.
"""
function luhf_steps(gui, csv)
    s = gui.session
    samp() = s.sample[]
    before = Dict{Symbol, Any}()   # state a step compares against, taken as it starts
    remember(f) = Lazy(_ -> (f(); Wait(0.05)))
    return [
        "starts empty" => ([Wait(0.5)], () -> begin
            @test isempty(s.run[])
            @test gui.signals.title.text[] == "no data loaded"
        end),
        "data format menu, there and back" => (
            [pick(() -> gui.format_menu, "ThermoFisher")..., pick(() -> gui.format_menu, "Agilent")...],
            () -> @test(s.format[] == "Agilent")),
        "Load data folder…" => (sidebar(gui, :load), () -> begin
            @test length(s.run[]) == 81
            @test s.status[].message == "Loaded 81 analyses from Lu-Hf"
        end),
        "browse with the table and ◀ ▶" => (
            [click(() -> cell(gui, 4, :name))..., click(() -> cell(gui, 2, :name))...,
             click(() -> center(window_button(gui, "▶")))...,
             click(() -> center(window_button(gui, "▶")))...,
             click(() -> center(window_button(gui, "◀")))...],
            () -> begin
                @test s.current[] == 3
                @test samp() === s.run[][3]
            end),
        "y scale menu, there and back" => (
            [pick(() -> gui.signals.scale_menu, "linear")...,
             remember(() -> before[:linear] = gui.signals.yscale[]),
             pick(() -> gui.signals.scale_menu, "log")...],
            () -> begin
                @test before[:linear] === identity
                @test gui.signals.yscale[] === Makie.pseudolog10
            end),
        "Method…: another method and back" => (
            [sidebar(gui, :method; settle = 1.0)...,
             click(() -> center(button(gui.method_dialog, "U-Pb")))...,
             click(() -> center(button(gui.method_dialog, "Lu-Hf")))...,
             click(() -> center(button(gui.method_dialog, "Apply")))...],
            () -> begin
                @test s.config[].name == "Lu-Hf"
                @test s.method[] isa KJ.Gmethod
                @test !isopen(gui.method_dialog)
            end),
        "tag BP and NIST612 in the group column" => (
            [click(() -> cell(gui, row(gui, "BP - 01"), :group))...,
             click(() -> center(button(gui.group_picker, "BP")))...,
             click(() -> cell(gui, row(gui, "NIST612p - 01"), :group))...,
             click(() -> center(button(gui.group_picker, "NIST612")))...],
            () -> begin
                m = s.method[]
                @test m.groups == Dict("BP - " => "BP", "NIST612p - " => "NIST612")
                @test m.standards == Set(["BP - "])
                @test count(x -> x.group == "BP - ", s.run[]) == 27
            end),
        "References…: NIST612 for mass bias" => (
            [sidebar(gui, :references)..., pick(() -> role_menu(gui, "NIST612p - "), "mass bias")...],
            () -> @test(s.method[].bias.standards == Set(["NIST612p - "]))),
        # The fit below uses BP only: KJ runs its outlier detection on every
        # tagged group, and NIST612p - 26 has a signal window shorter than 5
        # rows, which KJ can't take until it handles short windows.
        "References…: back to none, close" => (
            [pick(() -> role_menu(gui, "NIST612p - "), "none")..., close_dialog(gui.references)...],
            () -> begin
                @test KJgui.group_role(s.config[], "NIST612p - ") === :none
                @test !isopen(gui.references)
            end),
        "Interferences…: add Lu176 on Hf176" => (
            [sidebar(gui, :interferences)...,
             pick(() -> gui.interferences.menus[(:D, :add)], "Lu176"; settle = 1.0)...],
            () -> @test(s.method[].D.interferences["Lu176"].channel == "Lu175 -> 257")),
        # Removed again, for the same reason.
        "Interferences…: remove it, close" => (
            [click(() -> center(gui.interferences.buttons[(:D, 1)]); settle = 1.0)...,
             close_dialog(gui.interferences)...],
            () -> begin
                @test isempty(s.method[].D.interferences)
                @test !isopen(gui.interferences)
            end),
        "untag NIST612 in the group column" => (
            [click(() -> cell(gui, row(gui, "NIST612p - 01"), :group))...,
             click(() -> center(button(gui.group_picker, "untag (back to \"sample\")")))...],
            () -> begin
                @test s.method[].groups == Dict("BP - " => "BP")
                @test count(x -> x.group == KJgui.SAMPLE_GROUP, s.run[]) == 81 - 27
            end),
        "Options…: drift order, there and back" => (
            [sidebar(gui, :options)...,
             pick(() -> options_menu(gui, 2), "1")..., pick(() -> options_menu(gui, 2), "2")...,
             close_dialog(gui.options)...],
            () -> begin
                @test s.config[].ndrift == 2
                @test !isopen(gui.options)
            end),
        "Channels…: show Al27" => (
            [sidebar(gui, :channels)..., click(() -> center(channel_checkbox(gui, "Al27 -> 27")))...,
             close_dialog(gui.channels_dialog)...],
            () -> @test("Al27 -> 27" in gui.signals.shown[])),
        "+ ratio plot, Split and back to Combined" => (
            [click(() -> center(gui.ratios.add_button))...,
             click(() -> center(button(gui.add_ratio, "Add")))...,
             pick(() -> gui.ratios.mode_menu, "Split")...,
             remember(() -> before[:split] = !gui.ratios.combined[]),
             pick(() -> gui.ratios.mode_menu, "Combined")...],
            () -> begin
                @test length(gui.ratios.defs[]) == 1
                @test before[:split]
                @test gui.ratios.combined[]
            end),
        # The second signal window goes into the room the first drag frees; KJ
        # can't fit windows shorter than 5 rows until it handles short windows.
        "drag the signal window and t0, Ctrl-drag a second signal window" => (
            [remember(() -> (before[:swin_end] = samp().swin[1][2]; before[:t0] = samp().t0;
                             before[:ns] = length(samp().swin))),
             drag(() -> gui.signals.ax, () -> time_of(gui, samp().swin[1][2]),
                  () -> time_of(gui, samp().swin[1][2]) - 12)...,
             drag(() -> gui.signals.ax, () -> samp().t0, () -> samp().t0 + 2)...,
             drag(() -> gui.signals.ax, () -> time_of(gui, samp().swin[1][2] + 4),
                  () -> time_of(gui, samp().swin[1][2] + 14); ctrl = true)...],
            () -> begin
                @test samp().swin[1][2] < before[:swin_end]
                @test samp().t0 > before[:t0]
                @test length(samp().swin) == before[:ns] + 1
                @test all(w -> w[2] - w[1] + 1 >= 5, samp().swin)
            end),
        "double-click flags an outlier, again unflags it" => (
            [remember(() -> before[:row] = samp().swin[1][1] + 5),
             double_click(() -> pixel(gui.signals.ax, time_of(gui, before[:row])))...,
             remember(() -> before[:flagged] = samp().dat.outlier[before[:row]]),
             double_click(() -> pixel(gui.signals.ax, time_of(gui, before[:row])))...],
            () -> begin
                @test before[:flagged]
                @test !samp().dat.outlier[before[:row]]
            end),
        "Process" => (
            [sidebar(gui, :process; settle = 0.2)...,
             WaitUntil(() -> !s.busy[]; timeout = 300), Wait(0.5)],
            () -> begin
                @test s.fit[] isa KJ.Gfit
                @test !isopen(gui.processing)
            end),
        "a garnet's isochron and age, flag an isochron outlier" => (
            [click(() -> cell(gui, row(gui, "hogsbo_pul - 05"), :name); settle = 1.0)...,
             double_click(rightmost_isochron_point(gui))...],
            () -> begin
                @test samp().sname == "hogsbo_pul - 05"
                @test startswith(gui.biplot.plot.age_label[], "t = ")
                @test any(samp().dat.outlier)
            end),
        "Export results…" => (sidebar(gui, :export), () -> begin
            @test isfile(csv)
            @test countlines(csv) == 82   # a header and one line per analysis
        end),
        "Clear" => (sidebar(gui, :clear), () -> begin
            @test isempty(s.run[])
            @test isnothing(s.fit[])
            @test gui.signals.title.text[] == "no data loaded"
        end),
        "Load data folder… after Clear" => (sidebar(gui, :load), () -> begin
            @test !isempty(s.run[])
            @test startswith(s.status[].message, "Loaded ")
        end),
    ]
end

"""
    walkthrough_folder(folder, standard)

From an empty dashboard: load `folder`, tag the first analysis whose name
starts with `standard` (and with it all sharing its name prefix) as reference
material `standard`, Process, export and Clear.
"""
function walkthrough_folder(folder, standard)
    csv = joinpath(mktempdir(), "results.csv")
    gui = open_dashboard(; dialogs = ScriptedDialogs(folders = [folder], saves = [csv]))
    s = gui.session
    first_standard() = findfirst(x -> startswith(x.sname, standard), s.run[])
    steps = [
        "Load data folder…" => (sidebar(gui, :load), () -> begin
            @test startswith(s.status[].message, "Loaded ")
            @test !isnothing(first_standard())
        end),
        "tag $standard in the group column" => (
            [click(() -> cell(gui, first_standard(), :group))...,
             click(() -> center(button(gui.group_picker, standard)))...],
            () -> @test(!isempty(s.method[].standards))),
        "Process" => (
            [sidebar(gui, :process; settle = 0.2)...,
             WaitUntil(() -> !s.busy[]; timeout = 300), Wait(0.5)],
            () -> @test(!isnothing(s.fit[]))),
        "Export results…" => (sidebar(gui, :export), () -> begin
            @test isfile(csv)
            @test countlines(csv) == length(s.run[]) + 1
        end),
        "Clear" => (sidebar(gui, :clear), () -> @test(isempty(s.run[]))),
    ]
    @testset "walkthrough of $(basename(rstrip(folder, ['/', '\\']))), standard $standard" begin
        run_steps(gui, steps)
    end
    close_dashboard(gui)
    return
end

end # module

# Outside the `if`: a macro in a block is expanded before the block runs.
using Test

if abspath(PROGRAM_FILE) == @__FILE__
    using .KJguiWalkthrough
    @testset "KJgui GUI walkthroughs" begin
        walkthrough_luhf(joinpath(@__DIR__, "..", "Lu-Hf"))
        for arg in ARGS
            folder, standard = split(arg, '='; limit = 2)
            walkthrough_folder(abspath(folder), String(standard))
        end
    end
end
