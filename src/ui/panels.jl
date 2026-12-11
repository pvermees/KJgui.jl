# The plot panels of the dashboard's right column: count rates (KJ's `view`),
# heatbars, ratio plots (its "plot signals or ratios" option) and the isochron.

"""
Legend for `labels` drawn in `colors`, inside `ax`'s top-right corner. Built
from explicit entries rather than from the axis' plots, because the recipes
change their line plots lazily as the data changes.
"""
function series_legend!(ax::Axis, labels, colors)
    isempty(labels) && return nothing
    return axislegend(ax, [LineElement(; color, linewidth = 2) for color in colors], labels;
                      position = :rt, framevisible = false, labelsize = 9, patchsize = (14, 10),
                      padding = (4, 4, 2, 2), rowgap = 0, backgroundcolor = (:white, 0.6))
end

"""
Room for the y tick labels of every plot in the right column, the same for all
so their time axes line up; wide enough for the heatbars' channel names.
"""
const YTICKLABELSPACE = 66.0

"Y-axis transformations of KJ's `transformation` menu."
const Y_SCALES = ["log" => Makie.pseudolog10, "linear" => identity, "sqrt" => sqrt]

"Channels the count-rate plot shows by default: the method's, or all for concentrations."
default_channels(cfg::MethodConfig, chans) =
    is_concentration(cfg) ? collect(chans) : unique([c for c in cfg.channels if c in chans])

"""
Count rates of the analysis on screen, with the Channels button, prev/next
navigation, the y scale, and the channel selection (`shown`, `highlighted`) the
Channels dialog edits. Window edges and t0 can be dragged; double-click flags
an outlier.
"""
struct SignalPanel
    ax::Axis
    plot::SamplePlot
    shown::Observable{Vector{String}}
    highlighted::Observable{Vector{String}}
    yscale::Observable{Any}
    legend::Base.RefValue{Union{Nothing, Legend}}
    title::Label
    scale_menu::Menu
    channels_button::Button
end

function SignalPanel(strip, pos, s::Session, open_channels)
    channels_button = action_button!(open_channels, strip[1, 1], "Channels…"; width = 100)
    action_button!(() -> step!(s, -1), strip[1, 2], "◀"; width = 34)
    action_button!(() -> step!(s, +1), strip[1, 3], "▶"; width = 34)
    yscale = Observable{Any}(Makie.pseudolog10)
    scale_menu = choice_menu!(strip[1, 4], first.(Y_SCALES), "log"; width = 90) do name
        yscale[] = Dict(Y_SCALES)[name]
    end
    title = Label(strip[1, 5], lift(analysis_title, s.sample, s.current, s.run);
                  halign = :left, tellwidth = false, fontsize = 13)
    ax = Axis(pos; xlabel = "time [s]", ylabel = "signal [cps]", yscale = yscale[],
              yautolimitmargin = (0.0, 0.05), yticklabelspace = YTICKLABELSPACE)
    Makie.deactivate_interaction!(ax, :rectanglezoom)
    on(scale -> (ax.yscale = scale; reset_limits!(ax)), yscale)

    shown = Observable(default_channels(s.config[], channels(s)))
    highlighted = Observable(String[])
    plot = sampleplot!(ax, s.sample; channels = shown, highlight = highlighted,
                       fit = s.fit, method = s.method)
    panel = SignalPanel(ax, plot, shown, highlighted, yscale, Ref{Union{Nothing, Legend}}(nothing),
                        title, scale_menu, channels_button)

    # Reset the selection to the method's channels when those (or the run's
    # channels) change, not on every config edit, so the user's picks survive
    # tagging and option changes.
    defaults_for = lift((cfg, run) -> (cfg.name, cfg.channels, channels(s)), s.config, s.run;
                        ignore_equal_values = true)
    on(_ -> (shown[] = default_channels(s.config[], channels(s))), defaults_for)
    on(shown; update = true) do names
        isnothing(panel.legend[]) || delete!(panel.legend[])
        panel.legend[] = series_legend!(ax, names, series_colors(length(names)))
    end
    on(_ -> autolimits!(ax), s.current)
    window_drag!(ax, s)
    outlier_toggle!(ax, s)
    return panel
end

function analysis_title(samp, i, run)
    isnothing(samp) && return "no data loaded"
    return "$i/$(length(run))   $(samp.sname)   [$(samp.group)]   $(samp.datetime)"
end

"A ratio plot: numerators against one denominator, KJ's `setDen` view option."
struct RatioDef
    numerators::Vector{String}
    denominator::String
end

"""
Ratio plots stacked under the count rates, one slot per [`RatioDef`](@ref). A
slot shows its ratios on one axis (`combined`) or one axis each. The slots are
redrawn from `defs` whenever it or `combined` changes.
"""
struct RatioPanel
    layout::GridLayout
    defs::Observable{Vector{RatioDef}}
    combined::Observable{Bool}
    blocks::Vector{Makie.Block}
    axes::Vector{Axis}
    add_button::Button
    mode_menu::Menu
end

function RatioPanel(bar, layout::GridLayout, s::Session, signals::SignalPanel, open_add_dialog)
    add_button = action_button!(open_add_dialog, bar[1, 1], "+ ratio plot"; width = 110)
    combined = Observable(true)
    mode_menu = choice_menu!(bar[1, 2], ["Combined", "Split"], "Combined"; width = 100) do mode
        combined[] = mode == "Combined"
    end
    hint!(bar[1, 4], "Drag window edges or t0 to move them, Ctrl-drag to add a window, " *
                     "click one and press Delete to remove it, " *
                     "double-click to flag an outlier."; fontsize = 9)
    panel = RatioPanel(layout, Observable(RatioDef[]), combined, Makie.Block[], Axis[],
                       add_button, mode_menu)
    onany((_...) -> redraw!(panel, s, signals), panel.defs, combined)
    return panel
end

function redraw!(panel::RatioPanel, s::Session, signals::SignalPanel)
    foreach(delete!, panel.blocks)
    empty!(panel.blocks)
    empty!(panel.axes)
    trim!(panel.layout)
    row = 0
    for (i, def) in enumerate(panel.defs[])
        groups = panel.combined[] ? [def.numerators] : [[n] for n in def.numerators]
        colors = series_colors(length(def.numerators))
        for (j, nums) in enumerate(groups)
            row += 1
            ax = Axis(panel.layout[row, 1]; ylabel = "ratio", yscale = signals.yscale[],
                      yautolimitmargin = (0.0, 0.05), yticklabelspace = YTICKLABELSPACE,
                      xticklabelsvisible = false)
            Makie.deactivate_interaction!(ax, :rectanglezoom)
            cols = panel.combined[] ? colors : colors[j:j]
            ratioplot!(ax, s.sample; numerators = nums, denominator = def.denominator,
                       colors = cols, fit = s.fit, method = s.method)
            legend = series_legend!(ax, ["$n/$(def.denominator)" for n in nums], cols)
            outlier_toggle!(ax, s)
            push!(panel.axes, ax)
            push!(panel.blocks, ax)
            isnothing(legend) || push!(panel.blocks, legend)
            if j == 1
                close = Button(panel.layout[row, 1]; label = "×", width = 20, height = 20,
                               halign = :left, valign = :top, tellwidth = false,
                               tellheight = false)
                on(_ -> remove_ratio!(panel, i), close.clicks)
                push!(panel.blocks, close)
            end
        end
    end
    isempty(panel.axes) || linkxaxes!(signals.ax, panel.axes...)
    # Registered on the axis' scene, so a redraw's deleted axes take their
    # listeners with them.
    for ax in panel.axes
        on(scale -> (ax.yscale = scale; reset_limits!(ax)), ax.blockscene, signals.yscale)
        on(_ -> autolimits!(ax), ax.blockscene, s.current)
    end
    return panel
end

add_ratio!(panel::RatioPanel, def::RatioDef) = (panel.defs[] = [panel.defs[]; def]; panel)
remove_ratio!(panel::RatioPanel, i::Integer) = (panel.defs[] = deleteat!(copy(panel.defs[]), i); panel)

"Number of axes the ratio slots take."
naxes(panel::RatioPanel) = length(panel.axes)

"Channels of `shown` that `samp` has: the bars [`heatbars`](@ref) draws."
bar_channels(shown, samp::KJ.Sample) = filter(in(KJ.getChannels(samp)), shown)
bar_channels(shown, ::Nothing) = String[]

"""
Heatbars of the count-rate plot's channels (see [`heatbars`](@ref)), toggled by
the "+ heatbars" button next to "+ ratio plot". The time axis follows the count
rates; the bars do not zoom or pan vertically.
"""
struct HeatbarPanel
    ax::Axis
    plot::HeatBars
    channels::Observable{Vector{String}}
    shown::Observable{Bool}
    button::Button
end

function HeatbarPanel(button_pos, pos, s::Session, signals::SignalPanel)
    shown = Observable(false)
    button = action_button!(() -> (shown[] = !shown[]), button_pos,
                            lift(v -> v ? "− heatbars" : "+ heatbars", shown); width = 100)
    chans = lift(bar_channels, signals.shown, s.sample)
    ax = Axis(pos; yreversed = true, yticks = lift(c -> (eachindex(c), c), chans),
              yticklabelsize = 9, yticksvisible = false, yticklabelspace = YTICKLABELSPACE,
              xticklabelsvisible = false, xgridvisible = false, ygridvisible = false,
              yautolimitmargin = (0.0, 0.0), yzoomlock = true, ypanlock = true)
    Makie.deactivate_interaction!(ax, :rectanglezoom)
    plot = heatbars!(ax, s.sample; channels = chans)
    linkxaxes!(signals.ax, ax)
    on(_ -> autolimits!(ax), s.current)
    return HeatbarPanel(ax, plot, chans, shown, button)
end

"Height of the heatbars: a bar per channel, within bounds."
heatbar_height(panel::HeatbarPanel; bar = 16, min = 60, max = 320) =
    clamp(bar * length(panel.channels[]), min, max)

"Tera-Wasserburg concordia for ages from 1 Ma to 4.5 Ga, from KJ's U-Pb constants."
function concordia_curve(; n = 300)
    L5, L8, U58 = KJ.UPb_helper()
    ts = exp10.(range(0, log10(4500); length = n))
    return Point2f[Point2f(1 / expm1(L8 * t), U58 * expm1(L5 * t) / expm1(L8 * t)) for t in ts]
end

is_upb(m) = m isa KJ.Gmethod && m.name == "U-Pb"

"Biplot types available for a method: the concordia only exists for U-Pb."
biplot_kinds(m) = is_upb(m) ? ["Isochron", "Concordia"] : ["Isochron"]

"""
Isochron of the analysis on screen (PV's "live view"): raw count ratios before
processing; after it, KJ's internal isochron of the corrected ratios with its
age, drawn like the TUI's `KJ.internoplot` (from the origin, with the concordia
for U-Pb). For U-Pb the "Concordia" view zooms to the points instead.
Double-click a point to flag it as an outlier.
"""
struct BiplotPanel
    ax::Axis
    plot::BiPlot
    kind_menu::Menu
    show::Checkbox
    concordia::Lines
end

function BiplotPanel(header, pos, s::Session)
    Label(header[1, 1], "Internal isochron"; font = :bold, fontsize = 12, halign = :left)
    show = Checkbox(header[1, 2]; checked = true)
    Label(header[1, 3], "show"; fontsize = 11, halign = :left)
    kind_menu = Menu(header[1, 4]; options = biplot_kinds(s.method[]), default = "Isochron",
                     width = 110)
    Label(header[1, 5], ""; tellwidth = false)
    on(s.method) do m
        kinds = biplot_kinds(m)
        kinds == kind_menu.options[] || (kind_menu.options = kinds; kind_menu.i_selected = 1)
    end

    # Raw points are channel count ratios, corrected ones isotope ratios.
    names = lift(s.config, s.fit) do cfg, fit
        is_concentration(cfg) && return (P = "P", D = "D", d = "d")
        isnothing(fit) ? cfg.channels : KJ.default_ions(cfg.name)
    end
    ax = Axis(pos; xlabel = lift(n -> "$(n.P) / $(n.D)", names),
              ylabel = lift(n -> "$(n.d) / $(n.D)", names),
              title = lift((f, k) -> k == "Concordia" ? "Tera-Wasserburg concordia" :
                                     isnothing(f) ? "raw count ratios" : "corrected atomic ratios",
                           s.fit, kind_menu.selection),
              titlesize = 11, titlefont = :regular, yticklabelspace = YTICKLABELSPACE)
    Makie.deactivate_interaction!(ax, :rectanglezoom)
    chan(role) = lift(cfg -> cfg.channels[role], s.config)
    plot = biplot!(ax, s.sample; x_numerator = chan(:P), y_numerator = chan(:d),
                   denominator = chan(:D), method = s.method, fit = s.fit)
    # `KJ.internoplot` adds the concordia to every fitted U-Pb isochron.
    concordia_shown = lift((m, f, k) -> is_upb(m) && (k == "Concordia" || !isnothing(f)),
                           s.method, s.fit, kind_menu.selection)
    concordia = lines!(ax, lift(c -> c ? concordia_curve() : Point2f[], concordia_shown);
                       color = :black, linewidth = 1.5, xautolimits = false, yautolimits = false)
    outlier_toggle!(ax, s, plot)
    panel = BiplotPanel(ax, plot, kind_menu, show, concordia)
    onany((_...) -> reset_limits!(panel), s.current, s.fit, kind_menu.selection)
    return panel
end

"""
A fitted isochron gets `KJ.internoplot`'s view, from the origin to just past
the points and intercepts; raw ratios and the concordia view follow the points.
"""
function Makie.reset_limits!(panel::BiplotPanel)
    box = panel.plot.isochron[].limits
    if panel.kind_menu.selection[] == "Isochron" && !isnothing(box)
        limits!(panel.ax, box)
    else
        autolimits!(panel.ax)
    end
    return panel
end
