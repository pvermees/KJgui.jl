# The dashboard: a sidebar with KJ's top-level menu as buttons, the analysis
# table, and the plot panels, all driven by one `Session`.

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
    ratios::RatioPanel
    biplot::BiplotPanel
    buttons::Dict{Symbol, Button}
    format_menu::Menu
    status::Label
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

"Short description of the configured method for the sidebar."
function method_summary(cfg::MethodConfig)
    is_concentration(cfg) && return isempty(cfg.internal) ? "Concentrations" :
                                    "Concentrations ($(cfg.internal))"
    ions = KJ.default_ions(cfg.name)
    return "$(cfg.name): $(ions.P) → $(ions.D)"
end

"""
    Dashboard(s::Session; size = (1700, 1050), dialogs = NativeDialogs())

Build the dashboard figure for `s` without displaying it. `dialogs` answers
"Load data folder…" and "Export results…" (see [`FileDialogs`](@ref)).
"""
function Dashboard(s::Session; size = (1700, 1050), dialogs::FileDialogs = NativeDialogs())
    fig = Figure(; size, backgroundcolor = RGBf(0.98, 0.98, 0.97))
    sidebar = fig[1, 1] = GridLayout(; valign = :top)
    middle = fig[1, 2] = GridLayout()
    right = fig[1, 3] = GridLayout()
    colsize!(fig.layout, 1, Fixed(190))
    colsize!(fig.layout, 2, Fixed(480))
    # Fill the window rather than size to the sidebar's buttons.
    rowsize!(fig.layout, 1, Auto(false))
    status = Label(fig[2, 1:3], lift(st -> st.message, s.status); halign = :left, fontsize = 12,
                   color = lift(st -> status_color(st.level), s.status), tellwidth = false)

    table = sample_table!(middle[1, 1], s)

    strip = right[1, 1] = GridLayout()
    signals = SignalPanel(strip, right[2, 1], s)
    ratio_bar = right[3, 1] = GridLayout()
    ratio_slots = right[4, 1] = GridLayout()
    add_ratio = Ref{AddRatioDialog}()
    ratios = RatioPanel(ratio_bar, ratio_slots, s, signals, () -> open!(add_ratio[]))
    biplot_header = right[5, 1] = GridLayout()
    biplot = BiplotPanel(biplot_header, right[6, 1], s)
    rowsize!(right, 1, Fixed(34))
    rowsize!(right, 2, Auto(1.3))
    rowsize!(right, 3, Fixed(30))
    rowsize!(right, 5, Fixed(30))
    rowgap!(right, 6)

    # Dialogs, built once; their content is rebuilt from state on every open.
    add_ratio[] = AddRatioDialog(fig, s, ratios)
    method_dialog = MethodDialog(fig, s)
    references = ReferencesDialog(fig, s)
    channels_dialog = ChannelsDialog(fig, s, signals)
    interferences = InterferenceDialog(fig, s)
    options = OptionsDialog(fig, s)
    group_picker = GroupPicker(fig, s)
    group_cell_opens!(table, group_picker)
    processing = processing_modal!(fig, s.busy)

    # Sidebar: KJ's top menu, in its order.
    buttons = Dict{Symbol, Button}()
    width = 180
    heading!(sidebar[1, 1], "Data")
    format_menu = choice_menu!(f -> (s.format[] = f), sidebar[2, 1], DATA_FORMATS, s.format[];
                               width)
    on(f -> f == format_menu.selection[] || (format_menu.i_selected = option_index(DATA_FORMATS, f)),
       s.format)
    buttons[:load] = action_button!(sidebar[3, 1], "Load data folder…"; width) do
        folder = pick_folder(dialogs)
        isnothing(folder) || load!(s, folder)
    end
    Label(sidebar[4, 1], lift(f -> isempty(f) ? "(no folder)" : basename(rstrip(f, '/')), s.folder);
          fontsize = 10, color = MUTED_COLOR, halign = :left, tellwidth = false)
    heading!(sidebar[5, 1], "Method")
    buttons[:method] = action_button!(() -> open!(method_dialog), sidebar[6, 1],
                                      lift(method_summary, s.config); width)
    buttons[:references] = action_button!(() -> open!(references), sidebar[7, 1],
                                          "References…"; width)
    buttons[:interferences] = action_button!(() -> open!(interferences), sidebar[8, 1],
                                             "Interferences…"; width)
    buttons[:options] = action_button!(() -> open!(options), sidebar[9, 1], "Options…"; width)
    heading!(sidebar[10, 1], "View")
    buttons[:channels] = action_button!(() -> open!(channels_dialog), sidebar[11, 1],
                                        "Channels…"; width)
    heading!(sidebar[12, 1], "Results")
    buttons[:process] = action_button!(() -> process!(s), sidebar[13, 1],
                                       lift(b -> b ? "Processing…" : "Process", s.busy); width,
                                       buttoncolor = RGBf(0.80, 0.90, 0.87))
    buttons[:export] = action_button!(sidebar[14, 1], "Export results…"; width) do
        problem = export_problem(s)
        isnothing(problem) || return report!(s, :warn, problem)
        path = pick_save_path(dialogs, s.method[] isa KJ.Gmethod ? "csv,json" : "csv")
        isnothing(path) || export_results(s, path)
    end
    buttons[:clear] = action_button!(() -> clear!(s), sidebar[15, 1], "Clear"; width)
    rowgap!(sidebar, 6)

    dashboard = Dashboard(fig, s, dialogs, right, table, signals, ratios, biplot, buttons, format_menu, status,
                          method_dialog, references, channels_dialog, interferences, options,
                          add_ratio[], group_picker, processing, nothing)
    onany((_...) -> layout_modes!(dashboard), s.method, ratios.defs, ratios.combined,
          biplot.show.checked)
    layout_modes!(dashboard)
    return dashboard
end

"""
Size and show the right column's sections for the method type: concentrations
have no ratio plots or isochron. Sizing a row to zero is not enough to hide an
axis, which keeps drawing its decorations against a one-pixel box, so the
blocks are hidden as well.
"""
function layout_modes!(d::Dashboard)
    right = d.right
    geochron = !(d.session.method[] isa KJ.Cmethod)
    show_biplot = geochron && d.biplot.show.checked[]
    for block in (d.ratios.add_button, d.ratios.mode_menu)
        set_visible!(block, geochron)
    end
    foreach(b -> set_visible!(b, geochron), d.ratios.blocks)
    rowsize!(right, 4, geochron ? Fixed(170 * naxes(d.ratios)) : Fixed(0))
    for block in (d.biplot.ax, d.biplot.kind_menu)
        set_visible!(block, show_biplot)
    end
    rowsize!(right, 6, show_biplot ? Auto(1) : Fixed(0))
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
    display && (d.screen = Base.display(d.fig))
    return d
end
