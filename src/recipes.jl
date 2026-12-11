# Plot recipes for KJ samples. Each one takes a `KJ.Sample` (or `nothing`),
# derives everything it draws through the plot's compute graph, and draws its
# lines through one `plotlist!`, so the number of channels or ratios can change
# without preallocating children.

"Categorical colours for `n` series: tab10 while it suffices, tab20 beyond."
series_colors(n::Integer) =
    n == 0 ? RGBAf[] : Makie.categorical_colors(n <= 10 ? :tab10 : :tab20, max(n, 2))[1:n]

times(samp::KJ.Sample) = Vector{Float64}(samp.dat[!, 1])

"First and last time of each `(first_row, last_row)` window."
function window_edges(samp::KJ.Sample, wins)
    t = samp.dat[!, 1]
    n = length(t)
    return (Float64[t[clamp(a, 1, n)] for (a, _) in wins], Float64[t[clamp(b, 1, n)] for (_, b) in wins])
end

"""
Let a recipe's `sample` argument switch between `nothing` and a `KJ.Sample`.
The compute graph fixes a node's type at its first value: the dashboard creates
its plots before any data is loaded, so without this the first loaded analysis
(or the `nothing` after clearing) fails to convert.
"""
function allow_missing_sample!(p)
    T = Union{Nothing, KJ.Sample}
    Makie.ComputePipeline.set_type!(p.attributes[:converted], Tuple{T}, true)
    Makie.ComputePipeline.set_type!(p.attributes[:sample], T, true)
    return p
end

"""
Shaded blank and signal windows and the t0 line, shared by the time-resolved
recipes. Reads the `sample` input and the window colour attributes.
"""
function windows_and_t0!(p)
    map!(p, :sample, [:blank_lo, :blank_hi, :signal_lo, :signal_hi, :t0]) do samp
        isnothing(samp) && return (Float64[], Float64[], Float64[], Float64[], Float64[])
        return (window_edges(samp, samp.bwin)..., window_edges(samp, samp.swin)..., [samp.t0])
    end
    vspan!(p, p.blank_lo, p.blank_hi; color = p.blank_color)
    vspan!(p, p.signal_lo, p.signal_hi; color = p.signal_color)
    vlines!(p, p.t0; color = p.t0_color, linestyle = :dash, linewidth = 1)
    return p
end

"Signal-window prediction for a reference-material analysis, `nothing` otherwise."
signal_prediction(samp, m::KJ.Gmethod, fit::KJ.Gfit) =
    KJ.predict(samp, m, fit; generic_names = false)
signal_prediction(samp, m::KJ.Cmethod, fit::KJ.Cfit) =
    haskey(m.groups, samp.group) ? KJ.predict(samp, m, fit) : nothing

"""
`(blank, signal)` as `(times, DataFrame)` pairs of the fit's predictions for
`samp`; `signal` is `nothing` for analyses that are not reference materials.
KJ predicts on the window rows that are not outliers.
"""
function predictions(samp::KJ.Sample, method, fit)
    blank = (Vector{Float64}(KJ.bwinData(samp)[!, 1]), KJ.predict(samp, fit.blank))
    sig = signal_prediction(samp, method, fit)
    signal = isnothing(sig) ? nothing : (Vector{Float64}(KJ.swinData(samp)[!, 1]), sig)
    return blank, signal
end

"""
What a line plots from a table of signals (data or prediction): calling it on a
`DataFrame` gives the values, or `nothing` when the table lacks the channels.
"""
abstract type Column end

"One channel's count rate."
struct ChannelColumn <: Column
    channel::String
end
(c::ChannelColumn)(df) = c.channel in names(df) ? df[!, c.channel] : nothing

"""
`(num + offset) / (den + offset)`, as KJ's own ratio plots compute it: the
offset (`KJ.get_offset`) keeps the ratios positive so the axis can use a log
scale.
"""
struct RatioColumn <: Column
    num::String
    den::String
    offset::Float64
end
function (r::RatioColumn)(df)
    (r.num in names(df) && r.den in names(df)) || return nothing
    return (df[!, r.num] .+ r.offset) ./ (df[!, r.den] .+ r.offset)
end

label(c::ChannelColumn) = c.channel
label(r::RatioColumn) = "$(r.num)/$(r.den)"

"`column` of the analysis' data over time."
data_curve(samp::KJ.Sample, column::Column) = Point2f.(times(samp), column(samp.dat))

"`column` of the fit's predictions, the blank and signal parts NaN-separated."
function prediction_curve(blank, signal, column::Column)
    pts = Point2f[]
    for part in (blank, signal)
        isnothing(part) && continue
        t, df = part
        y = column(df)
        isnothing(y) && continue
        isempty(pts) || push!(pts, Point2f(NaN))
        append!(pts, Point2f.(t, y))
    end
    return pts
end

"Fit predictions for each of `columns`, or empty curves without a fit."
function fit_curves(samp, columns, method, fit)
    (isnothing(samp) || isnothing(fit)) && return [Point2f[] for _ in columns]
    blank, signal = predictions(samp, method, fit)
    return [prediction_curve(blank, signal, c) for c in columns]
end

"Points of `curves` at the analysis' outlier rows."
outlier_points(::Nothing, curves) = Point2f[]
function outlier_points(samp::KJ.Sample, curves)
    rows = findall(samp.dat.outlier)
    return Point2f[c[i] for c in curves for i in rows]
end

"Line specs: dashed fit predictions under labelled data lines, one colour per series."
function line_specs(curves, fits, labels, colors, linewidths, fit_linewidth)
    specs = PlotSpec[]
    for (fit, color) in zip(fits, colors)
        isempty(fit) || push!(specs, PlotSpec(:Lines, fit; color, linewidth = fit_linewidth,
                                              linestyle = :dash, inspectable = false))
    end
    for (curve, label, color, linewidth) in zip(curves, labels, colors, linewidths)
        push!(specs, PlotSpec(:Lines, curve; color, linewidth, label))
    end
    return specs
end

"The labelled lines of a recipe's plot list, which is what a `Legend` should show."
labelled_lines(p) =
    filter(c -> c isa Lines && haskey(c.attributes, :label) && c.label[] isa AbstractString,
           only(c for c in p.plots if c isa Makie.PlotList).plots)

"""
    sampleplot(samp::KJ.Sample; channels = automatic, ...)
    sampleplot!(ax, samp; kwargs...)

Count rates of one analysis over time: one line per channel, shaded blank and
signal windows, the t0 line, red crosses on outlier rows, and (given `fit` and
`method`) the fitted predictions as dashed lines in the channel's colour.

Lines are labelled with their channel, so `axislegend(ax)` lists them.
"""
@recipe SamplePlot (sample,) begin
    "Channels to draw, in colour order; `automatic` draws them all."
    channels = Makie.automatic
    "Channels drawn with a thicker line."
    highlight = String[]
    "Fit returned by `KJ.process!`; its predictions are drawn dashed."
    fit = nothing
    "Method the fit belongs to."
    method = nothing
    linewidth = 1.2
    highlight_linewidth = 3.0
    fit_linewidth = 1.5
    blank_color = (:steelblue, 0.15)
    signal_color = (:orange, 0.15)
    t0_color = :gray
    outlier_color = :red
    Makie.mixin_generic_plot_attributes()...
end

Makie.convert_arguments(::Type{<:SamplePlot}, s::KJ.Sample) = (s,)
Makie.convert_arguments(::Type{<:SamplePlot}, ::Nothing) = (nothing,)

function Makie.plot!(p::SamplePlot)
    allow_missing_sample!(p)
    windows_and_t0!(p)
    map!(p, [:sample, :channels], :columns) do samp, chans
        isnothing(samp) && return ChannelColumn[]
        available = KJ.getChannels(samp)
        names = chans === Makie.automatic ? available : filter(in(available), chans)
        return ChannelColumn.(names)
    end
    map!(p, [:sample, :columns], :curves) do samp, columns
        isnothing(samp) && return Vector{Point2f}[]
        return [data_curve(samp, c) for c in columns]
    end
    map!(fit_curves, p, [:sample, :columns, :method, :fit], :fit_curves)
    map!(outlier_points, p, [:sample, :curves], :outlier_points)
    map!(p, [:curves, :fit_curves, :columns, :highlight, :linewidth,
             :highlight_linewidth, :fit_linewidth],
         :line_specs) do curves, fits, columns, highlight, lw, hlw, flw
        widths = [c.channel in highlight ? hlw : lw for c in columns]
        return line_specs(curves, fits, label.(columns), series_colors(length(columns)),
                          widths, flw)
    end
    plotlist!(p, p.line_specs)
    scatter!(p, p.outlier_points; color = p.outlier_color, marker = :xcross,
             markersize = 10, inspectable = false)
    return p
end

Makie.get_plots(p::SamplePlot) = labelled_lines(p)

"""
One [`RatioColumn`](@ref) per numerator of `samp` against `den`, sharing the
offset KJ computes for the whole set. A numerator equal to the denominator, or
a channel the analysis lacks, is skipped.
"""
function ratio_columns(samp::KJ.Sample, nums, den)
    chans = KJ.getChannels(samp)
    valid = filter(c -> c in chans && c != den, nums)
    (isempty(valid) || !(den in chans)) && return RatioColumn[]
    offset = KJ.get_offset(samp; transformation = "log", channels = [valid; den],
                           num = "", den = den)
    return [RatioColumn(c, den, offset) for c in valid]
end

"""
    ratioplot(samp::KJ.Sample; numerators, denominator, ...)
    ratioplot!(ax, samp; kwargs...)

Isotope ratios of one analysis over time, one line per numerator against the
common denominator, with the same windows, t0 line, outlier crosses and dashed
fit predictions as [`sampleplot`](@ref). Lines are labelled `"num/den"`.
"""
@recipe RatioPlot (sample,) begin
    "Numerator channels."
    numerators = String[]
    "Common denominator channel."
    denominator = ""
    "One colour per numerator; `automatic` uses the categorical palette."
    colors = Makie.automatic
    "Fit returned by `KJ.process!`; its predictions are drawn dashed."
    fit = nothing
    "Method the fit belongs to."
    method = nothing
    linewidth = 1.5
    fit_linewidth = 1.25
    blank_color = (:steelblue, 0.15)
    signal_color = (:orange, 0.15)
    t0_color = :gray
    outlier_color = :red
    Makie.mixin_generic_plot_attributes()...
end

Makie.convert_arguments(::Type{<:RatioPlot}, s::KJ.Sample) = (s,)
Makie.convert_arguments(::Type{<:RatioPlot}, ::Nothing) = (nothing,)

function Makie.plot!(p::RatioPlot)
    allow_missing_sample!(p)
    windows_and_t0!(p)
    map!(p, [:sample, :numerators, :denominator], :columns) do samp, nums, den
        isnothing(samp) && return RatioColumn[]
        return ratio_columns(samp, nums, den)
    end
    map!(p, [:sample, :columns], :curves) do samp, columns
        isnothing(samp) && return Vector{Point2f}[]
        return [data_curve(samp, c) for c in columns]
    end
    map!(fit_curves, p, [:sample, :columns, :method, :fit], :fit_curves)
    map!(outlier_points, p, [:sample, :curves], :outlier_points)
    map!(p, [:curves, :fit_curves, :columns, :colors, :linewidth, :fit_linewidth],
         :line_specs) do curves, fits, columns, colors, lw, flw
        n = length(columns)
        cols = colors === Makie.automatic ? series_colors(n) : colors
        return line_specs(curves, fits, label.(columns), cols, fill(lw, n), flw)
    end
    plotlist!(p, p.line_specs)
    scatter!(p, p.outlier_points; color = p.outlier_color, marker = :xcross,
             markersize = 10, inspectable = false)
    return p
end

Makie.get_plots(p::RatioPlot) = labelled_lines(p)

"""
Count rate of `channel` above the blank, scaled to 0–1: the mean of the blank
rows is subtracted, negatives are clipped and the result is divided by its
maximum. All zero when nothing rises above the blank.
"""
function relative_intensity(samp::KJ.Sample, channel::AbstractString, blank_rows)
    cps = samp.dat[!, channel]
    blank = sum(view(cps, blank_rows)) / length(blank_rows)
    net = max.(cps .- blank, 0.0)
    top = maximum(net)
    return top > 0 ? net ./ top : net
end

"""
`(times, rows, colors)` of the heatbars: the colour of channel `j` at time `i`
is `colors[j]` with the channel's [`relative_intensity`](@ref) as opacity.
"""
function heatbar_colors(samp::KJ.Sample, channels, colors)
    blank_rows, _, _ = KJ.windows2selection(samp.bwin)
    mat = Matrix{RGBAf}(undef, nrow(samp.dat), length(channels))
    for (j, (chan, color)) in enumerate(zip(channels, colors))
        c = Makie.to_color(color)
        mat[:, j] .= RGBAf.(c.r, c.g, c.b, relative_intensity(samp, chan, blank_rows))
    end
    return (times(samp), collect(1.0:length(channels)), mat)
end

"""
    heatbars(samp::KJ.Sample; channels = automatic, colors = automatic)
    heatbars!(ax, samp; kwargs...)

One bar per channel over time, at y = 1, 2, …: the channel's colour, with the
count rate above the blank (scaled to its maximum) as opacity, so zoning and
inclusions show across all channels at once. Dashed lines mark the window
edges and t0.
"""
@recipe HeatBars (sample,) begin
    "Channels, one bar each; `automatic` draws them all."
    channels = Makie.automatic
    "One colour per drawn channel (`bar_names`); `automatic` uses the categorical palette."
    colors = Makie.automatic
    window_color = (:black, 0.45)
    t0_color = :gray
    Makie.mixin_generic_plot_attributes()...
end

Makie.convert_arguments(::Type{<:HeatBars}, s::KJ.Sample) = (s,)
Makie.convert_arguments(::Type{<:HeatBars}, ::Nothing) = (nothing,)

"A transparent heatbar cell: a heatmap needs at least one."
no_heatbars() = ([0.0, 1.0], [1.0], fill(RGBAf(0, 0, 0, 0), 2, 1))

function Makie.plot!(p::HeatBars)
    allow_missing_sample!(p)
    # Coloured like `sampleplot`: by position among the channels the analysis has.
    map!(p, [:sample, :channels], :bar_names) do samp, chans
        isnothing(samp) && return String[]
        available = KJ.getChannels(samp)
        return chans === Makie.automatic ? available : filter(in(available), chans)
    end
    map!(p, [:sample, :bar_names, :colors], [:bar_times, :bar_rows, :bar_colors]) do samp, names, colors
        (isnothing(samp) || isempty(names)) && return no_heatbars()
        cols = colors === Makie.automatic ? series_colors(length(names)) : colors
        return heatbar_colors(samp, names, cols)
    end
    map!(p, :sample, [:edges, :t0]) do samp
        isnothing(samp) && return (Float64[], Float64[])
        return (vcat(window_edges(samp, samp.bwin)..., window_edges(samp, samp.swin)...), [samp.t0])
    end
    heatmap!(p, p.bar_times, p.bar_rows, p.bar_colors)
    vlines!(p, p.edges; color = p.window_color, linestyle = :dash, linewidth = 1)
    vlines!(p, p.t0; color = p.t0_color, linestyle = :dash, linewidth = 1.5)
    return p
end

"""
Isochron points of `samp`: `(points, rows, outlier)` where `rows` maps each
point back to its row in `samp.dat`.

Before a fit these are the raw `x/den` vs `y/den` count ratios of the
signal-window rows, outliers included. With a geochronology fit they are KJ's
corrected atomic ratios (`KJ.atomic`) of the signal-window rows the fit used,
i.e. without the outliers.
"""
function isochron_points(samp::KJ.Sample, xnum, ynum, den, ::Nothing, ::Nothing)
    chans = KJ.getChannels(samp)
    all(in(chans), (xnum, ynum, den)) || return (Point2f[], Int[], Bool[])
    rows, _, _ = KJ.windows2selection(samp.swin)
    dat = samp.dat[rows, :]
    d = dat[!, den]
    # A zero denominator gives Inf, which would wreck the limits.
    finite(p) = all(isfinite, p) ? p : Point2f(NaN)
    pts = finite.(Point2f.(dat[!, xnum] ./ d, dat[!, ynum] ./ d))
    return (pts, rows, Vector{Bool}(dat.outlier))
end

function isochron_points(samp::KJ.Sample, xnum, ynum, den, m::KJ.Gmethod, fit::KJ.Gfit)
    a = KJ.atomic(samp, m, fit)
    sel, _, _ = KJ.windows2selection(samp.swin)
    rows = filter(r -> !samp.dat.outlier[r], sel)
    return (Point2f.(a.P ./ a.D, a.d ./ a.D), rows, falses(length(rows)))
end

"""
The internal isochron of a fitted analysis as `KJ.internoplot` draws it: the
line between the intercepts, its 2σ band, the age label and the plot box
(`nothing` when the fit is degenerate).
"""
struct Isochron
    line::Vector{Point2f}
    band_x::Vector{Float64}
    band_lo::Vector{Float64}
    band_hi::Vector{Float64}
    label::String
    limits::Union{Nothing, Rect2d}
end

Isochron() = Isochron(Point2f[], Float64[], Float64[], Float64[], "", nothing)

"""
`KJ.internoplot`'s plot box: from the origin to 5% beyond the farthest point
or 1σ beyond the intercepts. `nothing` if the intercepts are not finite and
positive.
"""
function internoplot_limits(points, x0, sx0, y0, sy0; margin = 1.05)
    finite = filter(p -> all(isfinite, p), points)
    xmax = margin * max(x0 + sx0, maximum(first, finite; init = -Inf))
    ymax = margin * max(y0 + sy0, maximum(last, finite; init = -Inf))
    (0 < xmax < Inf && 0 < ymax < Inf) || return nothing
    return Rect2d(0, 0, xmax, ymax)
end

"""
`"t = 1029 ± 12 Ma"`, with as many digits as the uncertainty supports. A
degenerate fit (zero or non-finite uncertainty) shows the age alone.
"""
function age_label(t, st)
    isfinite(t) || return "no age"
    (isfinite(st) && st > 0) || return "t = $(round(t; sigdigits = 4)) Ma (no uncertainty)"
    digits = max(2, ceil(Int, log10(abs(t / st))) + 2)
    return "t = $(round(t; sigdigits = digits)) ± $(round(st; sigdigits = 2)) Ma"
end

"""
Fit `KJ.internochron` through the analysis's corrected `points` and convert
its intercepts to an age, as `KJ.internoplot` does. The band spans the plot
box and propagates the (x0, y0) covariance through `y(x) = y0 - x y0 / x0`.
"""
function Isochron(samp::KJ.Sample, m::KJ.Gmethod, fit::KJ.Gfit, points; nsigma = 2, n = 50)
    x0, sx0, y0, sy0, rho = KJ.internochron(samp, m, fit)
    E = [sx0^2 rho * sx0 * sy0; rho * sx0 * sy0 sy0^2]
    age = KJ.x0y02t(x0, y0, E, m.name)
    label = age_label(age.t, age.st)
    limits = internoplot_limits(points, x0, sx0, y0, sy0)
    line = [Point2f(0, y0), Point2f(x0, 0)]
    isnothing(limits) && return Isochron(line, Float64[], Float64[], Float64[], label, nothing)
    xs = collect(range(0.0, limits.widths[1]; length = n))
    ys = @. y0 - xs * y0 / x0
    dy0 = @. xs * y0 / x0^2
    dx0 = @. 1 - xs / x0
    sy = @. sqrt(max(dy0^2 * E[1, 1] + 2 * dy0 * dx0 * E[1, 2] + dx0^2 * E[2, 2], 0))
    return Isochron(line, xs, ys .- nsigma .* sy, ys .+ nsigma .* sy, label, limits)
end

"""
    biplot(samp::KJ.Sample; x_numerator, y_numerator, denominator, method, fit)
    biplot!(ax, samp; kwargs...)

Inverse isochron of one analysis, one point per signal-window time step,
coloured by time. Before a fit the points are raw count ratios with outliers as
red crosses; with a geochronology `fit` they are corrected atomic ratios, with
KJ's internal isochron (`KJ.internochron`), its 2σ band and the age, as
`KJ.internoplot` draws them. `rows` maps each point to its row in the
analysis, for picking. `isochron[].limits` is `KJ.internoplot`'s plot box.
"""
@recipe BiPlot (sample,) begin
    "Channel for the x numerator (parent)."
    x_numerator = ""
    "Channel for the y numerator (sister isotope)."
    y_numerator = ""
    "Channel for the common denominator (daughter)."
    denominator = ""
    "Geochronology method; with `fit`, switches to corrected ratios."
    method = nothing
    "Fit returned by `KJ.process!`."
    fit = nothing
    markersize = 9
    point_colormap = :viridis
    outlier_color = :red
    isochron_color = :black
    isochron_linewidth = 2.0
    Makie.mixin_generic_plot_attributes()...
end

Makie.convert_arguments(::Type{<:BiPlot}, s::KJ.Sample) = (s,)
Makie.convert_arguments(::Type{<:BiPlot}, ::Nothing) = (nothing,)

# A fit only means corrected ratios when it is a geochronology one.
corrected(m::KJ.Gmethod, fit::KJ.Gfit) = (m, fit)
corrected(m, fit) = (nothing, nothing)

function Makie.plot!(p::BiPlot)
    allow_missing_sample!(p)
    map!(p, [:sample, :x_numerator, :y_numerator, :denominator, :method, :fit],
         [:points, :rows, :outlier]) do samp, xnum, ynum, den, m, fit
        isnothing(samp) && return (Point2f[], Int[], Bool[])
        return isochron_points(samp, xnum, ynum, den, corrected(m, fit)...)
    end
    map!(p, [:points, :outlier], [:inliers, :inlier_order, :outliers]) do pts, out
        keep = .!out
        return (pts[keep], Float64.(findall(keep)), pts[out])
    end
    map!(p, [:sample, :method, :fit, :points], :isochron) do samp, m, fit, pts
        (isnothing(samp) || isnothing(corrected(m, fit)[1])) && return Isochron()
        return Isochron(samp, m, fit, pts)
    end
    map!(iso -> (iso.line, iso.band_x, iso.band_lo, iso.band_hi, iso.label),
         p, :isochron, [:line, :band_x, :band_lo, :band_hi, :age_label])
    map!(c -> (Makie.to_color(c), 0.15), p, :isochron_color, :band_color)

    band!(p, p.band_x, p.band_lo, p.band_hi; color = p.band_color)
    lines!(p, p.line; color = p.isochron_color, linewidth = p.isochron_linewidth)
    scatter!(p, p.inliers; color = p.inlier_order, colormap = p.point_colormap,
             markersize = p.markersize)
    scatter!(p, p.outliers; color = p.outlier_color, marker = :xcross,
             markersize = p.markersize)
    # In the corner: the isochron's midpoint is usually far outside the data.
    text!(p, Point2f(0.98, 0.97); text = p.age_label, space = :relative, fontsize = 13,
          align = (:right, :top))
    return p
end

"""
Autolimits follow the points only, for the raw ratios and the concordia view.
The fitted isochron's view from the origin is `isochron[].limits`, which the
dashboard applies itself.
"""
function Makie.data_limits(p::BiPlot)
    scatters = [Makie.data_limits(c) for c in p.plots if c isa Scatter && !isempty(c[1][])]
    isempty(scatters) && return Rect3d(Point3d(NaN, NaN, 0), Vec3d(0))
    return reduce(union, scatters)
end
Makie.boundingbox(p::BiPlot, space::Symbol = :data) =
    Makie.apply_transform_and_model(p, Makie.data_limits(p))
