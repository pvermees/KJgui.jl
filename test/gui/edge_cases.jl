# Edge cases of the dashboard, driven like the walkthroughs with synthetic
# mouse and keyboard events only: the empty dashboard, loading mistakes, the
# table's ends, odd window gestures, dialogs dismissed every way, and the
# results guards. Each scenario starts from its own dashboard, so a failure
# in one does not cascade into the next.
#
# Included into `KJguiWalkthrough` (walkthrough.jl), whose helpers it uses.

"A step that runs `f()` and then waits briefly, e.g. to note state between gestures."
remember(f) = Lazy(_ -> (f(); Wait(0.05)))

"Resize the window to `w × h`, as dragging its border would."
window_size(gui, w, h) = Lazy(_ -> (resize!(gui.fig, w, h); Wait(0.5)))

"Press `key` with the mouse over `target()`."
key_over(target, key) = [Lazy(_ -> MouseTo(target())), Wait(0.2), KeyPress(key), Wait(0.4)]

"Click outside every dialog, on the backdrop's bottom-left corner."
backdrop(gui) = click(() -> Point2f(5, 5))

"The analysis on screen's signal window `i`'s middle row's time."
window_middle(gui, wins, i) = time_of(gui, sum(wins(gui.session.sample[])[i]) ÷ 2)

"""
    scenario(name, steps; data = nothing, dialogs = ScriptedDialogs())

Run `steps(gui)` (a `name => (events, check)` list, see [`run_steps`](@ref)) on a
fresh dashboard, with `data` loaded as Agilent if given.
"""
function scenario(name, steps; data = nothing, dialogs = ScriptedDialogs())
    gui = open_dashboard(; dialogs, path = data)
    @testset "$name" begin
        run_steps(gui, steps(gui))
    end
    close_dashboard(gui)
    return
end

"""
    edge_cases(data)

Every edge-case scenario, on `data` (KJgui's Lu-Hf test folder).
"""
function edge_cases(data)
    @testset "GUI edge cases" begin
        scenario("an empty dashboard", empty_steps)
        scenario("loading", loading_steps; dialogs = ScriptedDialogs(folders = fill(data, 6)))
        scenario("the table at its ends", table_steps; data)
        scenario("window gestures", window_steps; data)
        scenario("dialogs, every way out", dialog_steps; data)
        scenario("more gestures", gesture_steps; data)
        scenario("processing and results", results_steps; data,
                 dialogs = ScriptedDialogs(saves = [joinpath(mktempdir(), "iso.csv")]))
    end
    return
end

function empty_steps(gui)
    s = gui.session
    said = Dict{Symbol, String}()
    note(key) = remember(() -> said[key] = s.status[].message)
    dialogs = (gui.references, gui.method_dialog, gui.interferences, gui.options,
               gui.channels_dialog, gui.add_ratio)
    return [
        "Load data folder…, cancelled" => (press(gui, :load), () -> begin
            @test isempty(s.run[])
            @test !isopen(gui.format_dialog)
        end),
        "Update, Process and both exports say what is missing" => (
            [press(gui, :update)..., note(:update), press(gui, :process)..., note(:process),
             press(gui, :export)..., note(:export), press(gui, :internochrons)..., note(:iso)],
            () -> begin
                @test said[:update] == "Load a data folder first."
                @test occursin("Load a data folder", said[:process])
                @test occursin("Process", said[:export])
                @test occursin("Process", said[:iso])
            end),
        "every dialog opens and closes without data" => (
            [press(gui, :references)..., close_dialog(gui.references)...,
             press(gui, :method)..., close_dialog(gui.method_dialog)...,
             press(gui, :interferences)..., close_dialog(gui.interferences)...,
             press(gui, :options)..., close_dialog(gui.options)...,
             press(gui, :channels)..., close_dialog(gui.channels_dialog)...,
             click(() -> center(gui.ratios.add_button))..., close_dialog(gui.add_ratio)...],
            () -> @test(!any(isopen, dialogs))),
        "browse, y scale, heatbars and isochron kind" => (
            [click(() -> center(window_button(gui, "▶")))..., click(() -> center(window_button(gui, "◀")))...,
             pick(() -> gui.signals.scale_menu, "sqrt")...,
             click(() -> center(gui.heatbars.button))..., click(() -> center(gui.heatbars.button))...],
            () -> begin
                @test s.current[] == 0
                @test gui.signals.yscale[] === sqrt
                @test !gui.heatbars.shown[]
            end),
        "mouse and keys on the empty table and plots" => (
            [Lazy(_ -> MouseTo(center(gui.table))), Wait(0.2), Scroll((0, -3)), LeftClick(), Wait(0.3),
             key_over(() -> center(gui.signals.ax), Keyboard.delete)...,
             LeftClick(), Wait(0.3), KeyPress(Keyboard.backspace),
             double_click(() -> center(gui.signals.ax))...,
             drag(() -> gui.signals.ax, () -> 0.2, () -> 0.8; ctrl = true)...,
             double_click(() -> center(gui.biplot.ax))...],
            () -> @test(isempty(s.run[]))),
        "Clear with nothing loaded" => (press(gui, :clear), () -> @test(isempty(s.run[]))),
    ]
end

function loading_steps(gui)
    s = gui.session
    samp() = s.sample[]
    return [
        "Load, then Escape in the format prompt" => (
            [press(gui, :load; settle = 0.8)..., KeyPress(Keyboard.escape), Wait(0.4)],
            () -> begin
                @test isempty(s.run[])
                @test !isopen(gui.format_dialog)
            end),
        "Load, then close the format prompt" => (
            [press(gui, :load; settle = 0.8)..., close_dialog(gui.format_dialog)...],
            () -> begin
                @test isempty(s.run[])
                @test !isopen(gui.format_dialog)
            end),
        "Load, then click beside the format prompt" => (
            [press(gui, :load; settle = 0.8)..., backdrop(gui)...],
            () -> begin
                @test isempty(s.run[])
                @test !isopen(gui.format_dialog)
            end),
        "Load as the wrong format" => (load_folder(gui, "ThermoFisher"), () -> begin
            @test isempty(s.run[])
            @test s.status[].level === :error
        end, r"Could not read .* as ThermoFisher"),
        "Load as Agilent, add a window, Load again: a fresh run" => (
            [load_folder(gui, "Agilent")...,
             drag(() -> gui.signals.ax, () -> time_of(gui, samp().swin[1][2]) + 0.5,
                  () -> time_of(gui, size(samp().dat, 1)); ctrl = true)...,
             remember(() -> @test(length(samp().swin) == 2)),
             load_folder(gui, "Agilent")...],
            () -> begin
                @test length(s.run[]) == 81
                @test s.current[] == 1
                @test length(samp().swin) == 1
            end),
        "Update finds nothing new; Clear, then Update" => (
            [press(gui, :update)..., remember(() -> @test(s.status[].message == "No new analyses in Lu-Hf.")),
             press(gui, :clear)..., press(gui, :update)...],
            () -> begin
                @test isempty(s.run[])
                @test s.status[].message == "Load a data folder first."
            end),
    ]
end

function table_steps(gui)
    s, t = gui.session, gui.table
    before = Dict{Symbol, Any}()
    last_offset() = Makie.max_scroll_offset(t.plot)
    return [
        "the wheel stops at both ends" => (
            [Lazy(_ -> MouseTo(cell(gui, 3, :name))), Wait(0.2), Scroll((0, -60)), Wait(0.3),
             remember(() -> before[:bottom] = t.scroll_offset[]), Scroll((0, 60)), Wait(0.3)],
            () -> begin
                @test before[:bottom] == last_offset()
                @test t.scroll_offset[] == 0
            end),
        "track clicks page down and up" => (
            [click(() -> table_scrollbar(gui).bottom .+ Point2f(0, 25))...,
             remember(() -> before[:paged] = t.scroll_offset[]),
             click(() -> table_scrollbar(gui).top .- Point2f(0, 25))...],
            () -> begin
                @test before[:paged] == t.plot.visible_rows[]
                @test t.scroll_offset[] == 0
                @test s.current[] == 1          # the bar selects nothing
            end),
        "a click after scrolling selects the row under the cursor" => (
            [Lazy(_ -> MouseTo(cell(gui, 3, :name))), Scroll((0, -10)), Wait(0.3),
             click(() -> cell(gui, 40, :name))...],
            () -> @test(s.current[] == 40)),
        "the group cell after scrolling opens the picker for its analysis" => (
            [click(() -> cell(gui, 45, :group))...],
            () -> begin
                @test isopen(gui.group_picker)
                @test occursin(s.run[][45].sname, gui.group_picker.modal.title[])
            end),
        "◀ from the first analysis wraps to the last, ▶ back, the table follows" => (
            [close_dialog(gui.group_picker)..., Lazy(_ -> MouseTo(center(gui.table))), Wait(0.2),
             Scroll((0, 60)), Wait(0.2), click(() -> cell(gui, 1, :name))...,
             click(() -> center(window_button(gui, "◀")))...,
             remember(() -> before[:wrapped] = (s.current[], t.scroll_offset[] + t.plot.visible_rows[])),
             click(() -> center(window_button(gui, "▶")))...],
            () -> begin
                @test before[:wrapped] == (81, 81)
                @test s.current[] == 1
                @test t.scroll_offset[] == 0
            end),
        "a smaller window shows fewer rows, then more again" => (
            [Lazy(_ -> MouseTo(center(gui.table))), Wait(0.2), Scroll((0, -60)), Wait(0.2),
             remember(() -> before[:rows] = t.plot.visible_rows[]),
             remember(() -> before[:offset] = t.scroll_offset[]), window_size(gui, 1300, 650),
             remember(() -> before[:small] = (t.plot.visible_rows[], t.scroll_offset[] == before[:offset])),
             window_size(gui, 1700, 1050)],
            () -> begin
                @test before[:small][1] < before[:rows]
                @test before[:small][2]           # the top row stays where it was
                @test t.plot.visible_rows[] == before[:rows]
                @test t.scroll_offset[] == last_offset()
            end),
    ]
end

function window_steps(gui)
    s = gui.session
    samp() = s.sample[]
    before = Dict{Symbol, Any}()
    ax() = gui.signals.ax
    rows() = size(samp().dat, 1)
    last_time() = time_of(gui, rows())
    return [
        "on a garnet: Ctrl-drag a blank window and a signal window" => (
            [click(() -> cell(gui, row(gui, "hogsbo_pul - 05"), :name))...,
             remember(() -> before[:n] = (length(samp().bwin), length(samp().swin))),
             drag(ax, () -> time_of(gui, 2), () -> time_of(gui, 6); ctrl = true)...,
             drag(ax, () -> time_of(gui, samp().swin[1][2] + 2), last_time; ctrl = true)...],
            () -> @test((length(samp().bwin), length(samp().swin)) == before[:n] .+ 1)),
        "Delete with nothing selected removes nothing" => (
            [remember(() -> before[:wins] = (copy(samp().bwin), copy(samp().swin))),
             key_over(() -> pixel(ax(), time_of(gui, 1)), Keyboard.delete)...],
            () -> @test((samp().bwin, samp().swin) == before[:wins])),
        "click a blank window, Backspace removes it" => (
            [click(() -> pixel(ax(), window_middle(gui, x -> x.bwin, 1)); settle = 0.3)...,
             KeyPress(Keyboard.backspace), Wait(0.4)],
            () -> @test(length(samp().bwin) == length(before[:wins][1]) - 1)),
        "the last blank window stays" => (
            [click(() -> pixel(ax(), window_middle(gui, x -> x.bwin, 1)); settle = 0.3)...,
             KeyPress(Keyboard.delete), Wait(0.4)],
            () -> begin
                @test length(samp().bwin) == 1
                @test occursin("at least one blank window", s.status[].message)
            end),
        "Delete still works after closing a dialog with its text field focused" => (
            [press(gui, :options)..., click(() -> center(only(blocks(Makie.Textbox, gui.options))); settle = 0.3)...,
             close_dialog(gui.options)..., remember(() -> before[:ns2] = length(samp().swin)),
             click(() -> pixel(ax(), window_middle(gui, x -> x.swin, 2)); settle = 0.3)...,
             KeyPress(Keyboard.delete), Wait(0.4)],
            () -> begin
                @test length(samp().swin) == before[:ns2] - 1
                @test s.config[].PAcutoff == Inf          # nothing typed into the field
            end),
        "Delete with the mouse over the table removes nothing" => (
            [click(() -> pixel(ax(), window_middle(gui, x -> x.swin, 1)); settle = 0.3)...,
             key_over(() -> cell(gui, 3, :name), Keyboard.delete)...],
            () -> @test(length(samp().swin) == before[:ns2] - 1)),
        "a selection does not follow to the next analysis" => (
            [click(() -> pixel(ax(), window_middle(gui, x -> x.swin, 1)); settle = 0.3)...,
             click(() -> center(window_button(gui, "▶")))...,
             remember(() -> before[:next] = length(samp().swin)),
             key_over(() -> center(ax()), Keyboard.delete)...],
            () -> @test(length(samp().swin) == before[:next])),
        "double-clicks in the blank flag and unflag a row" => (
            [double_click(() -> pixel(ax(), time_of(gui, 20)))...,
             remember(() -> before[:flag] = samp().dat.outlier[nearest(gui, time_of(gui, 20))]),
             double_click(() -> pixel(ax(), time_of(gui, 20)))...],
            () -> begin
                @test before[:flag]
                @test !samp().dat.outlier[nearest(gui, time_of(gui, 20))]
            end),
        "a left edge dragged past its right edge stops one row short" => (
            drag(ax, () -> time_of(gui, samp().swin[1][1]), () -> time_of(gui, samp().swin[1][2]) + 5),
            () -> begin
                a, b = samp().swin[1]
                @test a == b - 1
            end),
        "a blank edge dragged past the analysis' end stops at its last row" => (
            drag(ax, () -> time_of(gui, samp().bwin[1][2]), () -> last_time() + 30),
            () -> @test(samp().bwin[1][2] == rows())),
        "t0 dragged past every window, and back, keeps them valid" => (
            [drag(ax, () -> samp().t0, () -> last_time() + 30)...,
             remember(() -> before[:far] = [samp().bwin; samp().swin]),
             drag(ax, () -> samp().t0, () -> time_of(gui, 2))...],
            () -> begin
                valid(wins) = all(((a, b),) -> 1 <= a < b <= rows(), wins)
                @test valid(before[:far])
                @test valid([samp().bwin; samp().swin])
            end),
    ]
end

"Row of the analysis on screen nearest to time `x`, as the plots pick it."
nearest(gui, x) = KJgui.nearest_row(gui.session.sample[], x)

function dialog_steps(gui)
    s = gui.session
    before = Dict{Symbol, Any}()
    return [
        "Escape closes a dialog" => ([press(gui, :options)..., KeyPress(Keyboard.escape), Wait(0.4)],
                                     () -> @test(!isopen(gui.options))),
        "Escape in a text field leaves it, a second Escape closes the dialog" => (
            [press(gui, :options)..., click(() -> center(only(blocks(Makie.Textbox, gui.options))); settle = 0.3)...,
             TypeText("12"), KeyPress(Keyboard.escape), Wait(0.3),
             remember(() -> before[:left] = (isopen(gui.options), only(blocks(Makie.Textbox, gui.options)).focused[])),
             KeyPress(Keyboard.escape), Wait(0.4)],
            () -> begin
                @test before[:left] == (true, false)
                @test !isopen(gui.options)
                @test s.config[].PAcutoff == Inf          # the typed text was dropped
            end),
        "a click beside a dialog closes it" => ([press(gui, :references)..., backdrop(gui)...],
                                                () -> @test(!isopen(gui.references))),
        "a click on Clear behind a dialog only closes the dialog" => (
            [press(gui, :references)..., press(gui, :clear)...],
            () -> begin
                @test !isopen(gui.references)
                @test length(s.run[]) == 81
            end),
        "Method…: a pick closed without Apply changes nothing" => (
            [press(gui, :method; settle = 1.0)..., click(() -> center(button(gui.method_dialog, "U-Pb")))...,
             close_dialog(gui.method_dialog)...],
            () -> @test(s.config[].name == "Lu-Hf")),
        "Options…: letters in the cutoff are refused, a number is taken" => (
            [press(gui, :options)..., type_into(() -> only(blocks(Makie.Textbox, gui.options)), "abc")...,
             remember(() -> before[:cutoff] = s.config[].PAcutoff),
             click(() -> relative_pos(only(blocks(Makie.Textbox, gui.options)), (0.97, 0.5)); settle = 0.3)...,
             fill(KeyPress(Keyboard.backspace), 12)..., TypeText("5e6"),
             KeyPress(Keyboard.enter), Wait(0.5), close_dialog(gui.options)...],
            () -> begin
                @test before[:cutoff] == Inf
                @test s.config[].PAcutoff == 5.0e6
            end),
        "Channels…: no channel at all, with heatbars on, then one back" => (
            [click(() -> center(gui.heatbars.button))..., press(gui, :channels)...,
             [e for c in copy(gui.signals.shown[]) for e in click(() -> center(channel_checkbox(gui, c)); settle = 0.3)]...,
             remember(() -> before[:none] = (copy(gui.signals.shown[]), copy(gui.heatbars.channels[]))),
             click(() -> center(channel_checkbox(gui, "Hf176 -> 258")))..., close_dialog(gui.channels_dialog)...],
            () -> begin
                @test before[:none] == (String[], String[])
                @test gui.heatbars.channels[] == ["Hf176 -> 258"]
                @test gui.heatbars.shown[]
            end),
        "the group picker: only this analysis, then untag it" => (
            [click(() -> cell(gui, 4, :group))...,
             click(() -> center(only(blocks(Makie.Checkbox, gui.group_picker))); settle = 0.3)...,
             click(() -> center(button(gui.group_picker, "BP")))...,
             remember(() -> before[:single] = count(x -> x.group == "BP", s.run[])),
             click(() -> cell(gui, 4, :group))...,
             click(() -> center(button(gui.group_picker, "untag (back to \"sample\")")))...],
            () -> begin
                @test before[:single] == 1
                @test all(x -> x.group == KJgui.SAMPLE_GROUP, s.run[])
            end),
        "concentrations and back: the right column follows" => (
            [press(gui, :method; settle = 1.0)...,
             click(() -> center(button(gui.method_dialog, KJgui.CONCENTRATION)))...,
             click(() -> center(button(gui.method_dialog, "Apply")))...,
             remember(() -> before[:conc] = (gui.biplot.ax.blockscene.visible[], gui.heatbars.ax.blockscene.visible[])),
             press(gui, :method; settle = 1.0)..., click(() -> center(button(gui.method_dialog, "Lu-Hf")))...,
             click(() -> center(button(gui.method_dialog, "Apply")))...],
            () -> begin
                @test before[:conc] == (false, true)   # no isochron; heatbars still there
                @test s.config[].name == "Lu-Hf"
                @test gui.biplot.ax.blockscene.visible[]
            end),
        "ratio plots: add, split, remove each" => (
            [click(() -> center(gui.ratios.add_button))..., click(() -> center(button(gui.add_ratio, "Add")))...,
             pick(() -> gui.ratios.mode_menu, "Split")...,
             click(() -> center(only(b for b in blocks(Makie.Button, gui.ratios.layout) if b.label[] == "×")))...],
            () -> @test(KJgui.naxes(gui.ratios) == 0)),
    ]
end

function results_steps(gui)
    s = gui.session
    before = Dict{Symbol, Any}()
    return [
        "Process without a standard says so" => (press(gui, :process), () -> begin
            @test isnothing(s.fit[])
            @test occursin("fractionation standard", s.status[].message)
        end),
        "tag BP, Process, and a second click while it runs" => (
            [click(() -> cell(gui, row(gui, "BP - 01"), :group))...,
             click(() -> center(button(gui.group_picker, "BP")))...,
             press(gui, :process; settle = 0.1)..., press(gui, :process; settle = 0.1)...,
             KeyPress(Keyboard.escape), remember(() -> before[:covered] = isopen(gui.processing) || !s.busy[]),
             WaitUntil(() -> !s.busy[]; timeout = 300), Wait(0.5)],
            () -> begin
                @test before[:covered]       # Escape does not lift the processing cover
                @test s.fit[] isa KJ.Gfit
                @test !isopen(gui.processing)
            end),
        "Export internal isochrons…" => (press(gui, :internochrons), () -> begin
            @test startswith(s.status[].message, "Exported 81 analyses")
        end),
        "Export results…, cancelled" => (
            [remember(() -> before[:said] = s.status[].message), press(gui, :export)...],
            () -> @test(s.status[].message == before[:said])),
        "a double-click on an isochron point flags its row" => (
            [click(() -> cell(gui, row(gui, "hogsbo_pul - 05"), :name))...,
             double_click(rightmost_isochron_point(gui))...],
            () -> @test(any(s.sample[].dat.outlier))),
        "an option changed after the fit drops it" => (
            [press(gui, :options)..., pick(() -> options_menu(gui, 2), "1")..., close_dialog(gui.options)...],
            () -> begin
                @test isnothing(s.fit[])
                @test occursin("Process again", s.status[].message)
            end),
        "Clear after a fit" => (press(gui, :clear), () -> begin
            @test isempty(s.run[])
            @test isnothing(s.fit[])
            @test gui.signals.title.text[] == "no data loaded"
        end),
    ]
end

"Centre of the analysis table's header cell of `column`."
function header(gui, column::Symbol; header_height = 28)
    p = cell(gui, gui.table.scroll_offset[] + 1, column)
    return Point2f(p[1], p[2] + 11 + header_height / 2)
end

"A point in the top-left corner of `ax`, away from the data."
corner(ax) = Point2f(minimum(ax.scene.viewport[]) .+ (12, widths(ax.scene.viewport[])[2] - 12))

function gesture_steps(gui)
    s = gui.session
    samp() = s.sample[]
    before = Dict{Symbol, Any}()
    return [
        "a double-click on empty isochron space flags nothing" => (
            [click(() -> cell(gui, row(gui, "hogsbo_pul - 05"), :name))...,
             double_click(() -> corner(gui.biplot.ax))...],
            () -> @test(!any(samp().dat.outlier))),
        "the isochron's show box hides and shows it" => (
            [click(() -> center(gui.biplot.show))..., remember(() -> before[:hidden] = gui.biplot.ax.blockscene.visible[]),
             click(() -> center(gui.biplot.show))...],
            () -> begin
                @test !before[:hidden]
                @test gui.biplot.ax.blockscene.visible[]
            end),
        "the table header, and a double-click on a row" => (
            [remember(() -> before[:current] = s.current[]), click(() -> header(gui, :name))...,
             remember(() -> before[:after_header] = s.current[]), double_click(() -> cell(gui, 7, :date))...],
            () -> begin
                @test before[:after_header] == before[:current]
                @test s.current[] == 7
                @test !isopen(gui.group_picker)
            end),
        "heatbars toggled ten times in a row" => (
            [Lazy(_ -> MouseTo(center(gui.heatbars.button))), Wait(0.2),
             [e for _ in 1:10 for e in (LeftClick(), Wait(0.25))]...],
            () -> @test(!gui.heatbars.shown[])),
        "zooming the count rates takes the heatbars along" => (
            [click(() -> center(gui.heatbars.button))..., Lazy(_ -> MouseTo(center(gui.signals.ax))), Wait(0.2),
             Scroll((0, 3)), Wait(0.4)],
            () -> begin
                lims(ax) = ax.finallimits[].origin[1], ax.finallimits[].widths[1]
                @test lims(gui.heatbars.ax) == lims(gui.signals.ax)
                @test lims(gui.signals.ax)[2] < time_of(gui, size(samp().dat, 1))
            end),
        "thick lines in Channels…" => (
            [press(gui, :channels)..., click(() -> center(channel_checkbox(gui, "Lu175 -> 175"; which = :thick)))...,
             close_dialog(gui.channels_dialog)...],
            () -> @test(gui.signals.highlighted[] == ["Lu175 -> 175"])),
        "Method…: U-Pb on Lu-Hf data, Process says what is missing, back" => (
            [press(gui, :method; settle = 1.0)..., click(() -> center(button(gui.method_dialog, "U-Pb")))...,
             click(() -> center(button(gui.method_dialog, "Apply")))...,
             remember(() -> before[:method] = s.config[].name), press(gui, :process)...,
             remember(() -> before[:said] = s.status[].message),
             press(gui, :method; settle = 1.0)..., click(() -> center(button(gui.method_dialog, "Lu-Hf")))...,
             click(() -> center(button(gui.method_dialog, "Apply")))...],
            () -> begin
                @test before[:method] == "U-Pb"
                @test isnothing(s.fit[])
                @test s.status[].level !== :error
                @test s.config[].name == "Lu-Hf"
            end),
    ]
end
