# The dashboard: the analysis table with the data buttons above it and the
# results buttons below, and the plot panels, all driven by one `Session`.

"""
Everything `run_gui` builds. `session` is the model; the panels and dialogs are
exposed for scripting and tests. `screen` is the window (`nothing` when built
without displaying). `dialogs` provides the folder to load and the export path.
"""
mutable struct Dashboard
    fig::Figure
    session::Session
    dialogs::FileDialogs
    right::GridLayout
    table::Table
    signals::SignalPanel
    heatbars::HeatbarPanel
    ratios::RatioPanel
    biplot::BiplotPanel
    buttons::Dict{Symbol, Button}
    status::Label
    format_dialog::FormatDialog
    method_dialog::MethodDialog
    references::ReferencesDialog
    channels_dialog::ChannelsDialog
    interferences::InterferenceDialog
    options::OptionsDialog
    add_ratio::AddRatioDialog
    group_picker::GroupPicker
    processing::Modal
    screen::Any
end

"Short description of the configured method for its button."
function method_summary(cfg::MethodConfig)
    is_concentration(cfg) && return isempty(cfg.internal) ? "Concentrations" :
                                    "Concentrations ($(cfg.internal))"
    ions = KJ.default_ions(cfg.name)
    return "$(cfg.name): $(ions.P) → $(ions.D)"
end

"""
`(key, f, label)` specs as a row of buttons filling the width of `pos`, each
as wide as its share of the labels' length, added to `buttons` by key.
"""
function button_row!(buttons, pos, specs)
    row = GridLayout(pos; tellwidth = false)
    for (i, (key, f, label)) in enumerate(specs)
        buttons[key] = action_button!(f, row[1, i], label; width = nothing, tellwidth = false)
        colsize!(row, i, Auto(length(to_value(label)) + 4))
    end
    colgap!(row, 6)
    return row
end

"""
Pick a folder and load it, asking for the format unless the files tell
(FIN2); see [`FormatDialog`](@ref).
"""
function load_dialog(s::Session, dialogs::FileDialogs, format_dialog::FormatDialog)
    folder = pick_folder(dialogs)
    isnothing(folder) && return
    is_fin2(folder) ? load!(s, folder) : open!(format_dialog, folder)
    return
end

"""
    Dashboard(s::Session; size = (1500, 1000), dialogs = NativeDialogs())

Build the dashboard figure for `s` without displaying it. `dialogs` answers
"Load data folder…" and the export buttons (see [`FileDialogs`](@ref)).
"""
function Dashboard(s::Session; size = (1500, 1000), dialogs::FileDialogs = NativeDialogs())
    fig = Figure(; size, backgroundcolor = RGBf(0.98, 0.98, 0.97))
    middle = fig[1, 1] = GridLayout()
    right = fig[1, 2] = GridLayout()
    colsize!(fig.layout, 1, Fixed(480))
    # Fill the window rather than size to the table's rows.
    rowsize!(fig.layout, 1, Auto(false))
    status = Label(fig[2, 1:2], lift(st -> st.message, s.status); halign = :left, fontsize = 12,
                   color = lift(st -> status_color(st.level), s.status), tellwidth = false)

    table = sample_table!(middle[3, 1], s)

    strip = right[1, 1] = GridLayout()
    channels_dialog = Ref{ChannelsDialog}()
    signals = SignalPanel(strip, right[2, 1], s, () -> open!(channels_dialog[]))
    ratio_bar = right[3, 1] = GridLayout()
    heatbars = HeatbarPanel(ratio_bar[1, 3], right[4, 1], s, signals)
    ratio_slots = right[5, 1] = GridLayout()
    add_ratio = Ref{AddRatioDialog}()
    ratios = RatioPanel(ratio_bar, ratio_slots, s, signals, () -> open!(add_ratio[]))
    biplot_header = right[6, 1] = GridLayout()
    biplot = BiplotPanel(biplot_header, right[7, 1], s)
    rowsize!(right, 1, Fixed(34))
    rowsize!(right, 2, Auto(1.3))
    rowsize!(right, 3, Fixed(30))
    rowsize!(right, 6, Fixed(30))
    rowgap!(right, 6)

    # Dialogs, built once; their content is rebuilt from state on every open.
    add_ratio[] = AddRatioDialog(fig, s, ratios)
    format_dialog = FormatDialog(fig, s)
    method_dialog = MethodDialog(fig, s)
    references = ReferencesDialog(fig, s)
    channels_dialog[] = ChannelsDialog(fig, s, signals)
    interferences = InterferenceDialog(fig, s)
    options = OptionsDialog(fig, s)
    group_picker = GroupPicker(fig, s)
    group_cell_opens!(table, group_picker)
    processing = processing_modal!(fig, s.busy)

    # KJ's top menu: the data and reference buttons above the table, the
    # results below it.
    buttons = Dict{Symbol, Button}(:channels => signals.channels_button)
    button_row!(buttons, middle[1, 1], [
        (:load, () -> load_dialog(s, dialogs, format_dialog), "Load data folder…"),
        (:update, () -> update!(s), "Update"),
        (:references, () -> open!(references), "References…"),
        (:clear, () -> clear!(s), "Clear")])
    button_row!(buttons, middle[2, 1], [
        (:method, () -> open!(method_dialog), lift(method_summary, s.config)),
        (:interferences, () -> open!(interferences), "Interferences…"),
        (:options, () -> open!(options), "Options…")])
    button_row!(buttons, middle[4, 1], [
        (:process, () -> process!(s), lift(b -> b ? "Processing…" : "Process", s.busy)),
        (:export, () -> export_dialog(s, dialogs, AnalysisResults()), "Export results…"),
        # The TUI's "Internal isochrons" export; its plot is the isochron panel.
        (:internochrons, () -> export_dialog(s, dialogs, InternalIsochrons()),
         "Export internal isochrons…")])
    buttons[:process].buttoncolor = RGBf(0.80, 0.90, 0.87)
    rowgap!(middle, 6)

    dashboard = Dashboard(fig, s, dialogs, right, table, signals, heatbars, ratios, biplot, buttons,
                          status, format_dialog, method_dialog, references, channels_dialog[],
                          interferences, options, add_ratio[], group_picker, processing, nothing)
    onany((_...) -> layout_modes!(dashboard), s.method, ratios.defs, ratios.combined,
          biplot.show.checked, heatbars.shown, heatbars.channels)
    layout_modes!(dashboard)
    return dashboard
end

"Ask where to save `what` and export it, or say why it cannot be exported."
function export_dialog(s::Session, dialogs::FileDialogs, what::ExportTable)
    problem = export_problem(s, what)
    isnothing(problem) || return report!(s, :warn, problem)
    path = pick_save_path(dialogs, save_filter(s.method[], what))
    isnothing(path) || export_results(s, path, what)
    return
end

"""
Size and show the right column's sections: the heatbars when toggled on, and
for the method type, since concentrations have no ratio plots or isochron. Sizing a row to zero is not enough to hide an
axis, which keeps drawing its decorations against a one-pixel box, so the
blocks are hidden as well.
"""
function layout_modes!(d::Dashboard)
    right = d.right
    geochron = !(d.session.method[] isa KJ.Cmethod)
    show_biplot = geochron && d.biplot.show.checked[]
    show_heatbars = d.heatbars.shown[]
    set_visible!(d.heatbars.ax, show_heatbars)
    rowsize!(right, 4, show_heatbars ? Fixed(heatbar_height(d.heatbars)) : Fixed(0))
    for block in (d.ratios.add_button, d.ratios.mode_menu)
        set_visible!(block, geochron)
    end
    foreach(b -> set_visible!(b, geochron), d.ratios.blocks)
    rowsize!(right, 5, geochron ? Fixed(170 * naxes(d.ratios)) : Fixed(0))
    for block in (d.biplot.ax, d.biplot.kind_menu)
        set_visible!(block, show_biplot)
    end
    rowsize!(right, 7, show_biplot ? Auto(1) : Fixed(0))
    return d
end

"""
    run_gui(; path = nothing, format = "Agilent", display = true, dialogs = NativeDialogs()) -> Dashboard

Open the KJ dashboard, loading the instrument files in `path` if given. Start
Julia with `--threads=auto` so processing runs beside the window. `dialogs`
answers the folder and export buttons (see [`FileDialogs`](@ref)).
"""
function run_gui(; path::Union{Nothing, AbstractString} = nothing, format::AbstractString = "Agilent",
                 display::Bool = true, dialogs::FileDialogs = NativeDialogs())
    set_theme!(colors = Makie.derive_colors(accent = RGBf(0.16, 0.52, 0.46)))
    s = Session(; format)
    isnothing(path) || load!(s, path)
    d = Dashboard(s; dialogs)
    if display
        d.screen = Base.display(d.fig; title = "KJgui")
        set_window_icon!(d.screen)
        fit_to_monitor!(d.fig, d.screen)
    end
    return d
end

"""
Shrink `fig` so `screen`'s window fits the primary monitor, as on a laptop with
display scaling, where the default size runs past the bottom of the screen and
hides the last table rows. `margin` leaves room for the taskbar and the title bar.
"""
function fit_to_monitor!(fig::Figure, screen::GLMakie.Screen; margin = (0.98, 0.9))
    GLFW = GLMakie.GLFW
    mode = GLFW.GetVideoMode(GLFW.GetPrimaryMonitor())
    # XWayland reports a 0×0 monitor: the size is unknown, so leave the window be.
    (mode.width > 0 && mode.height > 0) || return fig
    # Both in the OS's screen coordinates, which include its display scaling.
    scale = minimum(margin .* (mode.width, mode.height) ./ Tuple(GLFW.GetWindowSize(screen.glscreen)))
    scale < 1 && resize!(fig, round.(Int, size(fig.scene) .* scale)...)
    return fig
end

"""
The KJ logo at the sizes a window manager picks its icon from: below 64 pixels
the bracketed "KJ" alone, where the logo's plot would not show. Made by
`assets/logo/make_logo.jl`.
"""
window_icons(dir = joinpath(pkgdir(KJgui), "assets", "logo")) =
    [joinpath(dir, name) for name in ("kj_mark_16.png", "kj_mark_32.png", "kj_mark_48.png",
                                      "kj_logo_64.png", "kj_logo_128.png", "kj_logo_256.png")]

"""
Show the KJ logo instead of Makie's as the icon of `screen`'s window, or of the
Dock on macOS, where windows have none.
"""
function set_window_icon!(screen::GLMakie.Screen, icons = window_icons())
    if Sys.isapple()
        GLMakie.macos_set_dock_icon(last(icons))
    else
        GLMakie.GLFW.SetWindowIcon(screen.glscreen, Makie.load_icon.(icons))
    end
    return screen
end
