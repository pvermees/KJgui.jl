# Record the dashboard walkthrough (assets/walkthrough.mp4 and its poster).
#
#     julia --threads=auto --project=<env with KJgui> examples/record_demo.jl [output.mp4]
#
# Everything the video shows is driven by synthetic mouse and keyboard events
# (Makie's docs/fake_interaction.jl), never by calling KJgui functions, so the
# recording exercises the real event routing. `Lazy` events only compute where
# to move the mouse.
#
# The story follows KJ's own Lu-Hf test configuration and then its
# concentration test:
#
#  1. browse the run, look at the method (Lu-Hf channels, proxy isotopes)
#  2. tag BP as the fractionation standard and NIST612p as the reference glass,
#     make NIST612p the mass-bias standard
#  3. add the Lu176 interference on Hf176; the mass-shift check fires when the
#     on-mass Lu channel is picked instead of the shifted one
#  4. ratio plots, window and t0 dragging, a multi-part window, channels,
#     an outlier
#  5. Process: the Hogsbo garnet's isochron and age; flag an isochron outlier
#  6. concentrations: internal standard Al27 at 1.1167 wt%, Process

using KJgui, GLMakie
import KJ

include(joinpath(dirname(pathof(Makie)), "..", "..", "docs", "fake_interaction.jl"))
using .FakeInteraction: Wait, WaitUntil, MouseTo, LeftClick, LeftDown, LeftUp, Lazy,
                        KeyDown, KeyUp, TypeText, KeyPress, relative_pos, interaction_record

const DATA = joinpath(@__DIR__, "..", "test", "Lu-Hf")
const OUTPUT = get(ARGS, 1, joinpath(@__DIR__, "..", "assets", "walkthrough.mp4"))

# A hidden window: a visible one lets GLFW poll the real cursor, which would
# overwrite the synthetic positions.
GLMakie.activate!(; visible = false, framerate = 30)
gui = run_gui(; path = DATA, display = false)
s, fig = gui.session, gui.fig
resize!(fig, 1920, 1080)
screen = display(fig)
Makie.disconnect!(screen, Makie.mouse_position)
fig.scene.events.hasfocus[] = false

# Off camera: compile the first fit of each method type on a throwaway session.
let warm = KJgui.Session()
    KJgui.load!(warm, DATA)
    KJgui.tag!(warm, 1, "BP")
    wait(KJgui.process!(warm))
    KJgui.set_method!(warm, KJgui.CONCENTRATION)
    KJgui.tag!(warm, 3, "NIST612")
    KJgui.set_internal_standard!(warm, "Al27 -> 27", 11167)
    wait(KJgui.process!(warm))
end

# Held modifier keys are shown on screen, so Ctrl-drags are legible.
held = Observable(" ")
on(Makie.events(fig).keyboardbutton) do _
    ctrl = any(k -> k in (Keyboard.left_control, Keyboard.right_control),
               Makie.events(fig).keyboardstate)
    held[] = ctrl ? "Ctrl" : " "
end
text!(fig.scene, held; position = Point2f(960, 1030), space = :pixel, align = (:center, :top),
      fontsize = 42, font = :bold, color = RGBf(0.85, 0.15, 0.15), strokecolor = :white,
      strokewidth = 3, overdraw = true)

# --- where things are --------------------------------------------------------

center(block) = relative_pos(block, (0.5, 0.5))
row(name) = findfirst(samp -> samp.sname == name, s.run[])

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
button(d, label) = only(b for b in blocks(Makie.Button, d) if b.label[] == label)

# Table cells: column widths 40/140/170/110, rows 22 px under a 28 px header.
function cell(table, i, column_center)
    bb = table.layoutobservables.computedbbox[]
    top = bb.origin[2] + bb.widths[2] - 28
    return Point2f(bb.origin[1] + column_center, top - (i - table.scroll_offset[] - 0.5) * 22)
end
group_cell(i) = cell(gui.table, i, 405)
name_cell(i) = cell(gui.table, i, 110)

# Centre of option `label` in an open Menu, from the option rectangles Menu
# draws (in its list scene's pixel space).
function option(menu, label)
    i = findfirst(==(label), string.(menu.options[]))
    list = menu.blockscene.children[1]
    rect = list.plots[1].converted[][1][i]
    scroll = Makie.translation(list)[]
    return Point2f(minimum(list.viewport[]) .+ minimum(rect) .+ widths(rect) ./ 2 .+
                   Vec2f(scroll[1], scroll[2]))
end

"Type `query` into the searchable `menu()` and press Enter, which takes the top match."
search(menu, query; settle = 1.0) =
    [Lazy(_ -> MouseTo(center(menu()))), LeftClick(), Wait(0.5), TypeText(query), Wait(0.6),
     KeyPress(Keyboard.enter), Wait(settle)]

"Open `menu()` and pick `label`; `menu` is resolved when the events run."
pick(menu, label; settle = 0.6) =
    [Lazy(_ -> MouseTo(center(menu()))), LeftClick(), Wait(0.4),
     Lazy(_ -> MouseTo(option(menu(), label))), LeftClick(), Wait(settle)]

click(target; settle = 0.7) = [Lazy(_ -> MouseTo(target())), LeftClick(), Wait(settle)]

"Pixel position of data point `(x, y)` on `ax`."
function pixel(ax, x, y = nothing)
    lims, vp = ax.finallimits[], ax.scene.viewport[]
    fx = (x - lims.origin[1]) / lims.widths[1]
    fy = isnothing(y) ? 0.5 : (y - lims.origin[2]) / lims.widths[2]
    return Point2f(vp.origin[1] + fx * vp.widths[1], vp.origin[2] + fy * vp.widths[2])
end
counts = gui.signals.ax
samp() = s.sample[]
time_of(i) = Float64(samp().dat[i, 1])

"Drag on the count-rate axis from time `from()` to time `to()`."
drag(from, to; ctrl = false) = [
    Lazy(_ -> MouseTo(pixel(counts, from()))), Wait(0.4),
    (ctrl ? [KeyDown(Keyboard.left_control), Wait(0.1)] : [])...,
    LeftDown(), Wait(0.05), Lazy(_ -> MouseTo(pixel(counts, to()))), Wait(0.05), LeftUp(),
    (ctrl ? [Wait(0.05), KeyUp(Keyboard.left_control)] : [])..., Wait(0.9)]

double_click(target) = [Lazy(_ -> MouseTo(target())), Wait(0.2), LeftClick(), Wait(0.05),
                        LeftClick(), Wait(1.0)]

method_button(label) = () -> center(button(gui.method_dialog, label))
role_menu(group) = () -> begin
    menus = blocks(Makie.Menu, gui.references)
    menus[2 * findfirst(==(group), KJgui.groups(s))]   # (material, role) per row
end
interference_menu(key) = () -> gui.interferences.menus[key]
close_dialog(d) = click(() -> begin
    m = d.modal
    bb = m.content.layoutobservables.computedbbox[]
    pad, hh = m.contentpadding[], m.header_height[]
    Point2f(bb.origin[1] + bb.widths[1] + pad - hh / 2, bb.origin[2] + bb.widths[2] + pad + hh / 2)
end)

# --- the walkthrough ---------------------------------------------------------

events = [
    Wait(1.0),
    # 1. browse; the method as loaded
    click(() -> name_cell(4))..., click(() -> name_cell(2))...,
    click(() -> center(gui.buttons[:method]); settle = 1.0)...,
    click(method_button("U-Pb"); settle = 1.2)..., click(method_button("Lu-Hf"); settle = 1.5)...,
    click(() -> center(button(gui.method_dialog, "Apply")))...,

    # 2. reference materials, by prefix
    click(() -> group_cell(row("BP - 01")))...,
    click(() -> center(button(gui.group_picker, "BP")); settle = 1.0)...,
    click(() -> group_cell(row("NIST612p - 01")))...,
    click(() -> center(button(gui.group_picker, "NIST612")); settle = 1.0)...,
    click(() -> center(gui.buttons[:references]); settle = 1.2)...,
    pick(role_menu("NIST612p - "), "mass bias"; settle = 1.2)...,
    close_dialog(gui.references)...,

    # 3. the Lu176 interference on Hf176
    click(() -> center(gui.buttons[:interferences]); settle = 1.2)...,
    pick(interference_menu((:D, :add)), "Lu176"; settle = 1.6)...,
    # the on-mass Lu channel is flagged: wrong reaction-cell mass shift
    pick(interference_menu((:D, 1, :channel)), "Lu175 -> 175"; settle = 2.5)...,
    # remove it and add Lu176 again, which defaults to the shifted channel
    click(() -> center(gui.interferences.buttons[(:D, 1)]); settle = 1.0)...,
    pick(interference_menu((:D, :add)), "Lu176"; settle = 1.6)...,
    close_dialog(gui.interferences)...,

    # 4. looking at the data
    click(() -> center(gui.ratios.add_button))...,
    click(() -> center(button(gui.add_ratio, "Add")); settle = 1.0)...,
    pick(() -> gui.ratios.mode_menu, "Split"; settle = 1.0)...,
    drag(() -> time_of(samp().swin[1][2]), () -> time_of(samp().swin[1][2]) - 12)...,
    drag(() -> samp().t0, () -> samp().t0 + 2)...,
    drag(() -> time_of(samp().bwin[1][2] + 3),
         () -> time_of(KJgui.nearest_row(samp(), samp().t0) - 2); ctrl = true)...,
    click(() -> center(gui.buttons[:channels]); settle = 1.0)...,
    # show Al27: each channel row has a "show" and a "thick" checkbox
    click(() -> center(blocks(Makie.Checkbox, gui.channels_dialog)[
                           2 * findfirst(==("Al27 -> 27"), KJgui.channels(s)) - 1]); settle = 1.0)...,
    close_dialog(gui.channels_dialog)...,
    double_click(() -> pixel(counts, time_of(samp().swin[1][1] + 5),
                             nothing))...,

    # 5. Process, then a Hogsbo analysis' isochron
    click(() -> center(gui.buttons[:process]); settle = 0.2)...,
    WaitUntil(() -> !isnothing(s.fit[])), Wait(1.0),
    click(() -> name_cell(row("hogsbo_pul - 05")); settle = 2.0)...,
    double_click(() -> begin
        rightmost = argmax(p -> isfinite(p[1]) ? p[1] : -Inf, gui.biplot.plot.points[])
        pixel(gui.biplot.ax, rightmost...)
    end)...,
    click(() -> center(only(b for b in blocks(Makie.Button, fig.layout) if b.label[] == "▶")))...,
    click(() -> center(only(b for b in blocks(Makie.Button, fig.layout) if b.label[] == "▶"));
          settle = 1.5)...,

    # 6. concentrations
    click(() -> center(gui.buttons[:method]); settle = 1.0)...,
    click(method_button("Concentration"); settle = 1.2)...,
    search(() -> blocks(Makie.Menu, gui.method_dialog)[1], "Al27"; settle = 1.2)...,
    pick(() -> blocks(Makie.Menu, gui.method_dialog)[2], "other (wt%)")...,
    click(() -> center(only(blocks(Makie.Textbox, gui.method_dialog))); settle = 0.3)...,
    TypeText("1.1167"), KeyPress(Keyboard.enter), Wait(1.0),
    click(() -> center(button(gui.method_dialog, "Apply")); settle = 1.0)...,
    click(() -> center(gui.buttons[:process]); settle = 0.2)...,
    WaitUntil(() -> s.fit[] isa KJ.Cfit), Wait(1.0),
    click(() -> name_cell(row("NIST612p - 05")); settle = 2.5)...,
]

interaction_record(fig, OUTPUT, events; fps = 30, px_per_unit = 1)
println("Saved: ", OUTPUT)
