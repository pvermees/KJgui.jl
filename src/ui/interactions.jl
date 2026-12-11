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

"Whole window `index` of the blank or signal windows, as clicked to select it."
abstract type Window end

struct BlankWindow <: Window
    index::Int
end

struct SignalWindow <: Window
    index::Int
end

const BlankHandle = Union{BlankEdge, BlankWindow}
const SignalHandle = Union{SignalEdge, SignalWindow}

windows(samp::KJ.Sample, ::BlankHandle) = samp.bwin
windows(samp::KJ.Sample, ::SignalHandle) = samp.swin
set_windows!(s::Session, ::BlankHandle, wins) = set_blank_windows!(s, wins)
set_windows!(s::Session, ::SignalHandle, wins) = set_signal_windows!(s, wins)
window_kind(::BlankHandle) = "blank"
window_kind(::SignalHandle) = "signal"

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
    # Blank windows stretch their end with t0, signal windows their start; each
    # keeps at least one row after its (clamped) start, within the analysis.
    within(a, b) = (a′ = clamp(a, 1, n - 1); (a′, clamp(b, a′ + 1, n)))
    KJ.setBwin!(samp, [within(a, b + shift) for (a, b) in h.bwin])
    KJ.setSwin!(samp, [within(a + shift, b) for (a, b) in h.swin])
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

"The window of `samp` that contains time `x`, signal windows first, or `nothing`."
function window_at(samp::KJ.Sample, x::Real)
    t = samp.dat[!, 1]
    for (Win, wins) in ((SignalWindow, samp.swin), (BlankWindow, samp.bwin))
        i = findfirst(((a, b),) -> t[a] <= x <= t[b], wins)
        isnothing(i) || return Win(i)
    end
    return nothing
end

"Whether `w` still names a window of `samp`."
Base.isvalid(samp::KJ.Sample, w::Window) = w.index <= length(windows(samp, w))

"""
Remove window `w` of the analysis on screen. KJ needs at least one blank and
one signal window, so the last of either kind stays.
"""
function delete_window!(s::Session, w::Window)
    wins = collect(windows(s.sample[], w))
    length(wins) > 1 ||
        return report!(s, :warn, "An analysis needs at least one $(window_kind(w)) window.")
    deleteat!(wins, w.index)
    set_windows!(s, w, wins)
    return report!(s, :info, "Removed a $(window_kind(w)) window.")
end

"""
    window_drag!(ax, s)

Drag the window edges and t0 on `ax`. Hovering highlights the handle under the
cursor; Ctrl-dragging from empty space adds a window (a multi-part window in KJ's
terms). Clicking a window selects it, and Delete or Backspace removes it.
"""
function window_drag!(ax::Axis, s::Session)
    active = Ref{Union{Nothing, DragTarget}}(nothing)
    selected = Observable{Union{Nothing, Window}}(nothing)
    on(_ -> (selected[] = nothing), s.current)
    selected_span = lift(selected, s.sample) do w, samp
        (isnothing(w) || isnothing(samp) || !isvalid(samp, w)) && return (Float64[], Float64[])
        a, b = windows(samp, w)[w.index]
        return ([samp.dat[a, 1]], [samp.dat[b, 1]])
    end
    vspan!(ax, lift(first, selected_span), lift(last, selected_span); color = (:black, 0.08),
           strokecolor = (:black, 0.6), strokewidth = 1.5)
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
        elseif ev.type === MouseEventTypes.leftclick
            selected[] = window_at(samp, x)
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
    # Only with the cursor on the plot (not on a dialog above it), so Delete in
    # a dialog's text field never removes a window.
    on(events(ax.scene).keyboardbutton) do ev
        (ev.action === Keyboard.press && ev.key in (Keyboard.delete, Keyboard.backspace)) ||
            return Consume(false)
        w, samp = selected[], s.sample[]
        (isnothing(w) || isnothing(samp) || !isvalid(samp, w) ||
         !Makie.is_mouseinside(ax.scene; interactive = true)) && return Consume(false)
        selected[] = nothing
        delete_window!(s, w)
        return Consume(true)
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
    outlier_toggle!(ax, s, plot::BiPlot; radius = 12)

Double-click a point of the isochron to flag its row as an outlier: the point
nearest to the cursor, if it lies within `radius` pixels. A double-click on
empty space flags nothing.
"""
function outlier_toggle!(ax::Axis, s::Session, plot::BiPlot; radius = 12)
    Makie.register_interaction!(ax, :toggle_outlier) do ev::MouseEvent, _
        ev.type === MouseEventTypes.leftdoubleclick || return Consume(false)
        pts = plot.points[]
        isempty(pts) && return Consume(false)
        pixels_per_unit = widths(ax.scene.viewport[]) ./ ax.finallimits[].widths
        distance(p) = all(isfinite, p) ? sqrt(sum(abs2, (p .- ev.data) .* pixels_per_unit)) : Inf
        k = argmin(distance.(pts))
        distance(pts[k]) <= radius || return Consume(false)
        toggle_outlier!(s, plot.rows[][k])
        return Consume(true)
    end
    return ax
end
