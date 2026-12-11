# Record the dashboard walkthrough (assets/walkthrough.mp4 and its poster).
#
#     julia --threads=auto --project=<env with KJgui> examples/record_demo.jl [output.mp4]
#
# Everything the video shows is driven by synthetic mouse and keyboard events
# (Makie's FakeInteraction, through test/gui/driver.jl, which the GUI tests
# share), never by calling KJgui functions, so the recording exercises the real
# event routing. `Lazy` events only compute where to move the mouse.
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

# The gestures and locators the GUI tests use (test/gui/walkthrough.jl), with
# Makie's FakeInteraction events.
include(joinpath(@__DIR__, "..", "test", "gui", "driver.jl"))

const DATA = joinpath(@__DIR__, "..", "test", "Lu-Hf")
const OUTPUT = get(ARGS, 1, joinpath(@__DIR__, "..", "assets", "walkthrough.mp4"))

# A hidden window: a visible one lets GLFW poll the real cursor, which would
# overwrite the synthetic positions. Set after `run_gui`, whose `set_theme!`
# resets the screen configuration.
gui = run_gui(; path = DATA, display = false)
GLMakie.activate!(; visible = false, framerate = 30)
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

group_cell(i) = cell(gui, i, :group)
name_cell(i) = cell(gui, i, :name)
counts = () -> gui.signals.ax
samp() = s.sample[]
time_of(i) = Float64(samp().dat[i, 1])
method_button(label) = () -> center(button(gui.method_dialog, label))
interference_menu(key) = () -> gui.interferences.menus[key]

# --- the walkthrough ---------------------------------------------------------

events = [
    Wait(1.0),
    # 1. browse; the method as loaded
    click(() -> name_cell(4))..., click(() -> name_cell(2))...,
    click(() -> center(gui.buttons[:method]); settle = 1.0)...,
    click(method_button("U-Pb"); settle = 1.2)..., click(method_button("Lu-Hf"); settle = 1.5)...,
    click(() -> center(button(gui.method_dialog, "Apply")))...,

    # 2. reference materials, by prefix
    click(() -> group_cell(row(gui, "BP - 01")))...,
    click(() -> center(button(gui.group_picker, "BP")); settle = 1.0)...,
    click(() -> group_cell(row(gui, "NIST612p - 01")))...,
    click(() -> center(button(gui.group_picker, "NIST612")); settle = 1.0)...,
    click(() -> center(gui.buttons[:references]); settle = 1.2)...,
    pick(() -> role_menu(gui, "NIST612p - "), "mass bias"; settle = 1.2)...,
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
    drag(counts, () -> time_of(samp().swin[1][2]), () -> time_of(samp().swin[1][2]) - 12)...,
    drag(counts, () -> samp().t0, () -> samp().t0 + 2)...,
    drag(counts, () -> time_of(samp().bwin[1][2] + 3),
         () -> time_of(KJgui.nearest_row(samp(), samp().t0) - 2); ctrl = true)...,
    click(() -> center(gui.buttons[:channels]); settle = 1.0)...,
    # show Al27: each channel row has a "show" and a "thick" checkbox
    click(() -> center(channel_checkbox(gui, "Al27 -> 27")); settle = 1.0)...,
    close_dialog(gui.channels_dialog)...,
    double_click(() -> pixel(counts(), time_of(samp().swin[1][1] + 5),
                             nothing))...,

    # 5. Process, then a Hogsbo analysis' isochron
    click(() -> center(gui.buttons[:process]); settle = 0.2)...,
    WaitUntil(() -> !isnothing(s.fit[])), Wait(1.0),
    click(() -> name_cell(row(gui, "hogsbo_pul - 05")); settle = 2.0)...,
    double_click(() -> begin
        rightmost = argmax(p -> isfinite(p[1]) ? p[1] : -Inf, gui.biplot.plot.points[])
        pixel(gui.biplot.ax, rightmost...)
    end)...,
    click(() -> center(window_button(gui, "▶")))...,
    click(() -> center(window_button(gui, "▶"));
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
    click(() -> name_cell(row(gui, "NIST612p - 05")); settle = 2.5)...,
]

interaction_record(fig, OUTPUT, events; fps = 30, px_per_unit = 1)
println("Saved: ", OUTPUT)
