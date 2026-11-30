# Mouse interactions on the plots: dragging the blank/signal window edges and
# t0 on the count-rate axis (KJ's `Bwin`, `Swin` and `t0` view menus) and
# double-clicking points to flag outliers.

"A grabbable handle on the count-rate axis."
abstract type DragTarget end

"Left or right edge of window `index` of the blank (`BlankEdge`) or signal (`SignalEdge`) windows."
abstract type WindowEdge <: DragTarget end

struct BlankEdge <: WindowEdge
    index::Int
    side::Symbol   # :left or :right
end

struct SignalEdge <: WindowEdge
    index::Int
    side::Symbol
end

"""
The t0 marker. Windows move with it, by the rows the cursor moved from where
the drag started.
"""
struct T0Handle <: DragTarget
    start_row::Int
    bwin::Vector{Tuple{Int, Int}}
    swin::Vector{Tuple{Int, Int}}
end

windows(samp::KJ.Sample, ::BlankEdge) = samp.bwin
windows(samp::KJ.Sample, ::SignalEdge) = samp.swin
set_windows!(s::Session, ::BlankEdge, wins) = set_blank_windows!(s, wins)
set_windows!(s::Session, ::SignalEdge, wins) = set_signal_windows!(s, wins)

hover_color(::BlankEdge) = RGBAf(0.2, 0.5, 1.0, 0.95)
hover_color(::SignalEdge) = RGBAf(1.0, 0.55, 0.1, 0.95)
hover_color(::T0Handle) = RGBAf(0.4, 0.4, 0.4, 0.95)

function handle_time(samp::KJ.Sample, e::WindowEdge)
    a, b = windows(samp, e)[e.index]
    return Float64(samp.dat[e.side === :left ? a : b, 1])
end
handle_time(samp::KJ.Sample, ::T0Handle) = samp.t0

"Row of `samp` whose time is nearest to `x`."
nearest_row(samp::KJ.Sample, x::Real) = argmin(abs.(samp.dat[!, 1] .- x))

"The handle within `tol` of time `x` that is nearest to it, or `nothing`."
function nearest_handle(samp::KJ.Sample, x::Real, tol::Real)
    t = samp.dat[!, 1]
    best, best_distance = nothing, tol
    function consider(handle, at)
        distance = abs(at - x)
        distance <= best_distance && ((best, best_distance) = (handle, distance))
        return
    end
    for (Edge, wins) in ((BlankEdge, samp.bwin), (SignalEdge, samp.swin))
        for (i, (a, b)) in enumerate(wins)
            consider(Edge(i, :left), t[a])
            consider(Edge(i, :right), t[b])
        end
    end
    consider(T0Handle(nearest_row(samp, samp.t0), collect(samp.bwin), collect(samp.swin)),
             samp.t0)
    return best
end

"Move `handle` to time `x`. Returns whether anything changed."
function drag!(s::Session, e::WindowEdge, x::Real)
    samp = s.sample[]
    row = nearest_row(samp, x)
    wins = collect(windows(samp, e))
    a, b = wins[e.index]
    moved = e.side === :left ? (min(row, b - 1), b) : (a, max(row, a + 1))
    moved == (a, b) && return false
    wins[e.index] = moved
    set_windows!(s, e, wins)
    return true
end

function drag!(s::Session, h::T0Handle, x::Real)
    samp = s.sample[]
    row = nearest_row(samp, x)
    row == nearest_row(samp, samp.t0) && return false
    n = nrow(samp.dat)
    shift = row - h.start_row
    KJ.setBwin!(samp, [(clamp(a, 1, n), clamp(b + shift, a + 1, n)) for (a, b) in h.bwin])
    KJ.setSwin!(samp, [(clamp(a + shift, 1, n - 1), clamp(b, a + shift + 1, n)) for (a, b) in h.swin])
    KJ.sett0!(samp, Float64(samp.dat[row, 1]))
    notify(s.sample)
    return true
end

"""
Start a new one-row window at time `x`: a blank window left of t0, a signal
window right of it. Returns its right edge, so the drag that created it can grow it.
"""
function add_window!(s::Session, x::Real)
    samp = s.sample[]
    row = clamp(nearest_row(samp, x), 1, nrow(samp.dat) - 1)
    edge = x < samp.t0 ? BlankEdge(length(samp.bwin) + 1, :right) :
                         SignalEdge(length(samp.swin) + 1, :right)
    set_windows!(s, edge, [windows(samp, edge); (row, row + 1)])
    return edge
end

"""
    window_drag!(ax, s)

Drag the window edges and t0 on `ax`. Hovering highlights the handle under the
cursor; Ctrl-dragging from empty space adds a window (a multi-part window in KJ's
terms).
"""
function window_drag!(ax::Axis, s::Session)
    active = Ref{Union{Nothing, DragTarget}}(nothing)
    edges = lift(s.sample) do samp
        isnothing(samp) && return Float64[]
        t = samp.dat[!, 1]
        return Float64[t[i] for w in (samp.bwin..., samp.swin...) for i in w]
    end
    vlines!(ax, edges; color = (:black, 0.4), linewidth = 1)
    hover = Observable(Float64[])
    hover_rgba = Observable(RGBAf(0, 0, 0, 0))
    vlines!(ax, hover; color = hover_rgba, linewidth = 4)

    function show_hover!(handle)
        if isnothing(handle)
            isempty(hover[]) || (hover[] = Float64[])
        else
            hover_rgba[] = hover_color(handle)
            hover[] = [handle_time(s.sample[], handle)]
        end
    end

    Makie.register_interaction!(ax, :window_drag) do ev::MouseEvent, _
        samp = s.sample[]
        isnothing(samp) && return Consume(false)
        x = ev.data[1]
        tol = 0.01 * ax.finallimits[].widths[1]
        if ev.type === MouseEventTypes.over && isnothing(active[])
            show_hover!(nearest_handle(samp, x, tol))
            return Consume(false)
        elseif ev.type === MouseEventTypes.leftdragstart
            ctrl = Makie.ispressed(ax, Makie.Keyboard.left_control) ||
                   Makie.ispressed(ax, Makie.Keyboard.right_control)
            active[] = ctrl ? add_window!(s, x) : nearest_handle(samp, x, tol)
            show_hover!(active[])
            return Consume(!isnothing(active[]))
        elseif ev.type === MouseEventTypes.leftdrag && !isnothing(active[])
            drag!(s, active[], x) && show_hover!(active[])
            return Consume(true)
        elseif ev.type === MouseEventTypes.leftdragstop && !isnothing(active[])
            active[] = nothing
            show_hover!(nearest_handle(samp, x, tol))
            return Consume(true)
        end
        return Consume(false)
    end
    return ax
end

"""
    outlier_toggle!(ax, s)

Double-click a time-resolved axis to flag (or unflag) the analysis' row nearest
to the cursor as an outlier.
"""
function outlier_toggle!(ax::Axis, s::Session)
    Makie.register_interaction!(ax, :toggle_outlier) do ev::MouseEvent, _
        (ev.type === MouseEventTypes.leftdoubleclick && !isnothing(s.sample[])) ||
            return Consume(false)
        toggle_outlier!(s, nearest_row(s.sample[], ev.data[1]))
        return Consume(true)
    end
    return ax
end

"""
    outlier_toggle!(ax, s, plot::BiPlot)

Double-click a point of the isochron to flag its row as an outlier. Distances
are measured relative to the axis limits, so both axes weigh equally.
"""
function outlier_toggle!(ax::Axis, s::Session, plot::BiPlot)
    Makie.register_interaction!(ax, :toggle_outlier) do ev::MouseEvent, _
        ev.type === MouseEventTypes.leftdoubleclick || return Consume(false)
        pts = plot.points[]
        isempty(pts) && return Consume(false)
        w = ax.finallimits[].widths
        distance(p) = isfinite(p[1]) && isfinite(p[2]) ? sum(abs2, (p .- ev.data) ./ w) : Inf
        k = argmin(distance.(pts))
        isfinite(distance(pts[k])) || return Consume(false)
        toggle_outlier!(s, plot.rows[][k])
        return Consume(true)
    end
    return ax
end
