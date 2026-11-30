# The plot panels of the dashboard's right column: count rates (KJ's `view`),
# ratio plots (its "plot signals or ratios" option) and the isochron.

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

"Y-axis transformations of KJ's `transformation` menu."
const Y_SCALES = ["log" => Makie.pseudolog10, "linear" => identity, "sqrt" => sqrt]

"Channels the count-rate plot shows by default: the method's, or all for concentrations."
default_channels(cfg::MethodConfig, chans) =
    is_concentration(cfg) ? collect(chans) : unique([c for c in cfg.channels if c in chans])

"""
Count rates of the analysis on screen, with prev/next navigation, the y scale,
and the channel selection (`shown`, `highlighted`) the Channels dialog edits.
Window edges and t0 can be dragged; double-click flags an outlier.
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
end

function SignalPanel(strip, pos, s::Session)
    action_button!(() -> step!(s, -1), strip[1, 1], "◀"; width = 34)
    action_button!(() -> step!(s, +1), strip[1, 2], "▶"; width = 34)
    yscale = Observable{Any}(Makie.pseudolog10)
    scale_menu = choice_menu!(strip[1, 3], first.(Y_SCALES), "log"; width = 90) do name
        yscale[] = Dict(Y_SCALES)[name]
    end
    title = Label(strip[1, 4], lift(analysis_title, s.sample, s.current, s.run);
                  halign = :left, tellwidth = false, fontsize = 13)
    ax = Axis(pos; xlabel = "time [s]", ylabel = "signal [cps]", yscale = yscale[],
              yautolimitmargin = (0.0, 0.05), yticklabelspace = 50.0)
    Makie.deactivate_interaction!(ax, :rectanglezoom)
    on(scale -> (ax.yscale = scale; reset_limits!(ax)), yscale)

    shown = Observable(default_channels(s.config[], channels(s)))
    highlighted = Observable(String[])
    plot = sampleplot!(ax, s.sample; channels = shown, highlight = highlighted,
                       fit = s.fit, method = s.method)
    panel = SignalPanel(ax, plot, shown, highlighted, yscale, Ref{Union{Nothing, Legend}}(nothing),
                        title, scale_menu)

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
    hint!(bar[1, 3], "Drag window edges or t0 to move them, Ctrl-drag to add a window, " *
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
                      yautolimitmargin = (0.0, 0.05), yticklabelspace = 50.0,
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

"Tera-Wasserburg concordia for ages from 1 Ma to 4.5 Ga, from KJ's U-Pb constants."
function concordia_curve(; n = 300)
    L5, L8, U58 = KJ.UPb_helper()
    ts = exp10.(range(0, log10(4500); length = n))
    return Point2f[Point2f(1 / expm1(L8 * t), U58 * expm1(L5 * t) / expm1(L8 * t)) for t in ts]
end

"Biplot types available for a method: the concordia only exists for U-Pb."
biplot_kinds(m) = m isa KJ.Gmethod && m.name == "U-Pb" ? ["Isochron", "Concordia"] : ["Isochron"]

"""
Isochron of the analysis on screen (PV's "live view"): raw count ratios before
processing, corrected ratios with the fitted isochron and age after. For U-Pb
it can show the Tera-Wasserburg concordia instead. Double-click a point to flag
it as an outlier.
"""
struct BiplotPanel
    ax::Axis
    plot::BiPlot
    kind_menu::Menu
    show::Checkbox
    concordia::Lines
end

function BiplotPanel(header, pos, s::Session)
    Label(header[1, 1], "Isochron"; font = :bold, fontsize = 12, halign = :left)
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
              titlesize = 11, titlefont = :regular, yticklabelspace = 50.0)
    Makie.deactivate_interaction!(ax, :rectanglezoom)
    chan(role) = lift(cfg -> cfg.channels[role], s.config)
    plot = biplot!(ax, s.sample; x_numerator = chan(:P), y_numerator = chan(:d),
                   denominator = chan(:D), method = s.method, fit = s.fit)
    concordia = lines!(ax, lift(k -> k == "Concordia" ? concordia_curve() : Point2f[],
                                kind_menu.selection);
                       color = :black, linewidth = 1.5, xautolimits = false, yautolimits = false)
    onany((_...) -> autolimits!(ax), s.current, s.fit)
    outlier_toggle!(ax, s, plot)
    return BiplotPanel(ax, plot, kind_menu, show, concordia)
end
