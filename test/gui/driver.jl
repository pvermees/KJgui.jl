# Drive the KJgui dashboard with synthetic mouse and keyboard events, through
# Makie's real event routing (Makie's FakeInteraction events: MouseTo,
# LeftClick, Lazy, WaitUntil, TypeText, ...). The same events record the
# walkthrough videos (examples/record_demo.jl, through `interaction_record`)
# and run the GUI tests (test/gui/walkthrough.jl, through `interaction_play`).
#
# Needs KJgui and GLMakie loaded; include it into the module that uses it.

using KJgui, GLMakie
import KJ
using Logging: Logging, LogLevel, with_logger, AbstractLogger

include("fake_interaction.jl")
using .FakeInteraction: Wait, WaitUntil, MouseTo, LeftClick, LeftDown, LeftUp, Lazy, KeyDown,
                        KeyUp, TypeText, KeyPress, Scroll, relative_pos, interaction_record
const FI = FakeInteraction

# --- file dialogs ------------------------------------------------------------

"""
    ScriptedDialogs(; folders = String[], saves = String[])

Answers the dashboard's "Load data folder…" and "Export results…" from queues,
as a user picking those paths would; an empty queue is a cancelled dialog.
"""
struct ScriptedDialogs <: KJgui.FileDialogs
    folders::Vector{String}
    saves::Vector{String}
end
ScriptedDialogs(; folders = String[], saves = String[]) = ScriptedDialogs(folders, saves)

KJgui.pick_folder(d::ScriptedDialogs) = isempty(d.folders) ? nothing : popfirst!(d.folders)
KJgui.pick_save_path(d::ScriptedDialogs, filter::AbstractString) =
    isempty(d.saves) ? nothing : popfirst!(d.saves)

# --- the window --------------------------------------------------------------

"""
    open_dashboard(; dialogs = ScriptedDialogs(), path = nothing, size = (1700, 1050))

The dashboard in a hidden window without a render loop: frames are drawn when
the driver asks for them. The window's real cursor is disconnected, so only
synthetic mouse positions reach the figure.
"""
function open_dashboard(; dialogs::KJgui.FileDialogs = ScriptedDialogs(), path = nothing,
                        size = (1700, 1050))
    gui = KJgui.run_gui(; path, display = false, dialogs)
    resize!(gui.fig, size...)
    screen = GLMakie.Screen(; visible = false, start_renderloop = false)
    display(screen, gui.fig)
    Makie.disconnect!(screen, Makie.mouse_position)
    gui.fig.scene.events.hasfocus[] = false
    gui.screen = screen
    return gui
end

"Close the window and every screen GLMakie keeps."
close_dashboard(gui) = (close(gui.screen); GLMakie.closeall(); nothing)

# --- playing events ----------------------------------------------------------

struct LogEntry
    level::LogLevel
    message::String
    file::String
    line::Int
end
Base.show(io::IO, r::LogEntry) = print(io, r.level, " @ ", basename(r.file), ":", r.line, ": ", r.message)

"Collects log records at or above `min_level`, for checking after the fact."
struct RecordingLogger <: AbstractLogger
    min_level::LogLevel
    records::Vector{LogEntry}
end
RecordingLogger(min_level = Logging.Warn) = RecordingLogger(min_level, LogEntry[])
Logging.min_enabled_level(l::RecordingLogger) = l.min_level
Logging.shouldlog(::RecordingLogger, args...) = true
Logging.catch_exceptions(::RecordingLogger) = false
function Logging.handle_message(l::RecordingLogger, level, message, _module, group, id, file, line;
                                kwargs...)
    text = sprint() do io
        print(io, message)
        for (k, v) in kwargs
            print(io, "\n  ", k, " = ")
            v isa Exception ? showerror(io, v) : print(io, v)
        end
    end
    push!(l.records, LogEntry(level, text, string(something(file, "")), something(line, 0)))
    return
end

"The log records of level error, which a GUI step must not produce."
errors(records) = filter(r -> r.level >= Logging.Error, records)

"""
    interaction_play(gui, events; fps = 30) -> log records

Run FakeInteraction `events` against the dashboard as `interaction_record`
does (same event handling and virtual clock: one `events.tick` per frame, which
Makie's double-click detection reads), without recording a video. A frame is
drawn after every event, so drawing errors surface at the step that caused
them. `WaitUntil` sleeps in real time between frames so background work (a fit)
can finish; everything else runs as fast as it can.

Makie logs errors raised in event callbacks instead of throwing them, so the
records logged at warning level or above are returned: check them with
[`errors`](@ref).
"""
function interaction_play(gui, events::AbstractVector; fps = 30)
    fig = gui.fig
    scene = fig.scene
    logger = RecordingLogger()
    # Continue the clock of an earlier call: restarting it at 0 would put a
    # click on the same widget as one in an earlier call less than Makie's
    # double-click interval apart, and the second click would count as double.
    last_tick = scene.events.tick[]
    ticks = Makie.TickController(fig, 1 / fps)
    if last_tick.state == Makie.OneTimeRenderTick
        ticks.frame_counter = last_tick.count + 1
        Makie.next_tick!(ticks)
    end
    try
        with_logger(logger) do
            Makie.update_state_before_display!(fig)
            frame = 0
            t = 0.0
            for raw in events
                event = raw isa Lazy ? raw.f(fig) : raw
                t_event = t
                start = Point2f(scene.events.mouseposition[])
                len = FI.duration(event, start)
                foreach(e -> scene.events.mousebutton[] = e, FI.mouseevents_start(event))
                foreach(e -> scene.events.keyboardbutton[] = e, FI.keyboardevents_start(event))
                dropped = FI.droppedfiles_start(event)
                isempty(dropped) || (scene.events.dropped_files[] = dropped)
                foreach(p -> scene.events.mouseposition[] = Tuple(p), FI.mousepositions_start(event, start))
                prev = 0.0
                while t < t_event + len
                    event isa WaitUntil && event.pred() && break
                    dt = t - t_event
                    foreach(e -> scene.events.mousebutton[] = e, FI.mouseevents_frame(event, dt))
                    foreach(p -> scene.events.mouseposition[] = Tuple(p),
                            FI.mousepositions_frame(event, start, dt))
                    foreach(c -> scene.events.unicode_input[] = c, FI.unicode_inputs_frame(event, dt, prev))
                    foreach(sc -> scene.events.scroll[] = sc, FI.scrollevents_frame(event, dt, prev))
                    prev = dt
                    Makie.next_tick!(ticks)
                    event isa WaitUntil ? sleep(1 / fps) : yield()
                    frame += 1
                    t = frame / fps
                end
                foreach(e -> scene.events.mousebutton[] = e, FI.mouseevents_end(event))
                foreach(e -> scene.events.keyboardbutton[] = e, FI.keyboardevents_end(event))
                foreach(p -> scene.events.mouseposition[] = Tuple(p), FI.mousepositions_end(event, start))
                Makie.colorbuffer(gui.screen)
            end
        end
    finally
        Makie.stop!(ticks)
    end
    return logger.records
end

# --- where things are --------------------------------------------------------

center(block) = relative_pos(block, (0.5, 0.5))

"Blocks of type `T` in `layout`, nested grids included."
function blocks(T, layout::GridLayout)
    out = T[]
    for c in layout.content
        c.content isa GridLayout ? append!(out, blocks(T, c.content)) :
        c.content isa T && push!(out, c.content)
    end
    return out
end
blocks(T, d::KJgui.Dialog) = blocks(T, d.modal.content.layout)

"""
The button labelled `label` in dialog `d`. Errors when the dialog shows it only
in part: a click there would hit nothing, as it would for a user.
"""
function button(d::KJgui.Dialog, label)
    b = only(b for b in blocks(Makie.Button, d) if b.label[] == label)
    bb, area = b.layoutobservables.computedbbox[], Makie.content_scene(d.modal).viewport[]
    # one pixel of slack: viewports are whole pixels, layout boxes are not
    inside = all(minimum(area) .- 1 .<= minimum(bb)) && all(maximum(bb) .<= maximum(area) .+ 1)
    inside || error("Button \"$label\" lies outside the visible part of its dialog ($bb, visible: $area)")
    return b
end
"A button of the main window by its label, e.g. the sample browser's `\"▶\"`."
window_button(gui, label) = only(b for b in blocks(Makie.Button, gui.fig.layout) if b.label[] == label)

"Index of the analysis called `name` in the run."
row(gui, name) = findfirst(samp -> samp.sname == name, gui.session.run[])

"""
Centre of cell (`i`, `column`) of the analysis table, with `i` the analysis'
index in the run and `column` one of `KJgui.TABLE_COLUMNS`.
"""
function cell(gui, i, column::Symbol; row_height = 22, header_height = 28)
    table = gui.table
    widths = table.column_widths[]
    c = findfirst(==(column), KJgui.TABLE_COLUMNS)
    bb = table.layoutobservables.computedbbox[]
    top = bb.origin[2] + bb.widths[2] - header_height
    x = bb.origin[1] + sum(widths[1:(c - 1)]; init = 0.0f0) + widths[c] / 2
    return Point2f(x, top - (i - table.scroll_offset[] - 0.5) * row_height)
end

"Centre of option `label` in an open Menu, from the option rectangles Menu draws."
function option(menu, label)
    i = findfirst(==(label), string.(menu.options[]))
    isnothing(i) && error("Menu has no option $(repr(label)): $(string.(menu.options[]))")
    list = menu.blockscene.children[1]
    rect = list.plots[1].converted[][1][i]
    scroll = Makie.translation(list)[]
    return Point2f(minimum(list.viewport[]) .+ minimum(rect) .+ widths(rect) ./ 2 .+
                   Vec2f(scroll[1], scroll[2]))
end

"The close button in the header of dialog `d`."
function close_button(d::KJgui.Dialog)
    m = d.modal
    bb = m.content.layoutobservables.computedbbox[]
    pad, hh = m.contentpadding[], m.header_height[]
    return Point2f(bb.origin[1] + bb.widths[1] + pad - hh / 2, bb.origin[2] + bb.widths[2] + pad + hh / 2)
end

"The References dialog's role menu (\"used for\") of reference group `group`."
function role_menu(gui, group)
    menus = blocks(Makie.Menu, gui.references)
    return menus[2 * findfirst(==(group), KJgui.groups(gui.session))]   # (material, role) per row
end

"The Channels dialog's \"show\" (or `:thick`) checkbox of `channel`."
function channel_checkbox(gui, channel; which = :show)
    i = findfirst(==(channel), KJgui.channels(gui.session))
    return blocks(Makie.Checkbox, gui.channels_dialog)[2i - (which === :show)]
end

"Menu `i` of the Options dialog: blank, drift and down-hole order."
options_menu(gui, i) = blocks(Makie.Menu, gui.options)[i]

"Pixel position of data point `(x, y)` on `ax` (vertical middle without `y`)."
function pixel(ax, x, y = nothing)
    lims, vp = ax.finallimits[], ax.scene.viewport[]
    fx = (x - lims.origin[1]) / lims.widths[1]
    fy = isnothing(y) ? 0.5 : (y - lims.origin[2]) / lims.widths[2]
    return Point2f(vp.origin[1] + fx * vp.widths[1], vp.origin[2] + fy * vp.widths[2])
end

# --- gestures: event lists; targets are functions, resolved when they run ----

click(target; settle = 0.7) = [Lazy(_ -> MouseTo(target())), LeftClick(), Wait(settle)]

"Open `menu()` and pick `label`."
pick(menu, label; settle = 0.6) =
    [Lazy(_ -> MouseTo(center(menu()))), LeftClick(), Wait(0.4),
     Lazy(_ -> MouseTo(option(menu(), label))), LeftClick(), Wait(settle)]

"Type `query` into the searchable `menu()` and press Enter, which takes the top match."
search(menu, query; settle = 1.0) =
    [Lazy(_ -> MouseTo(center(menu()))), LeftClick(), Wait(0.5), TypeText(query), Wait(0.6),
     KeyPress(Keyboard.enter), Wait(settle)]

"Click into `textbox()`, type `text` and press Enter."
type_into(textbox, text; settle = 1.0) =
    [click(() -> center(textbox()); settle = 0.3)..., TypeText(text), KeyPress(Keyboard.enter),
     Wait(settle)]

"Drag on `ax()` from data x `from()` to `to()`, holding Ctrl if `ctrl`."
drag(ax, from, to; ctrl = false) = [
    Lazy(_ -> MouseTo(pixel(ax(), from()))), Wait(0.4),
    (ctrl ? [KeyDown(Keyboard.left_control), Wait(0.1)] : [])...,
    LeftDown(), Wait(0.05), Lazy(_ -> MouseTo(pixel(ax(), to()))), Wait(0.05), LeftUp(),
    (ctrl ? [Wait(0.05), KeyUp(Keyboard.left_control)] : [])..., Wait(0.9)]

"""
Double-click `target()`. Makie takes two clicks as a double click when their
releases are less than 0.2 s apart (on the tick clock), which two `LeftClick`s
of 0.15 s each never are: press and release directly.
"""
double_click(target) = [Lazy(_ -> MouseTo(target())), Wait(0.2), LeftDown(), LeftUp(), Wait(0.08),
                        LeftDown(), LeftUp(), Wait(1.0)]

close_dialog(d) = click(() -> close_button(d))
