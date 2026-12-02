# The analysis table (KJ's `tabulate`) and the group picker that tags
# analyses as reference materials (KJ's `fractionation` / `glass` menus).

const TABLE_COLUMNS = [:idx, :name, :date, :group]
"Column of the group cell, which opens the group picker."
const GROUP_COLUMN = 4

table_data(run) = Dict{Symbol, Any}(
    :idx => collect(eachindex(run)), :name => [s.sname for s in run],
    :date => [string(s.datetime) for s in run], :group => [s.group for s in run])

"""
    sample_table!(pos, s; row_height, header_height) -> Table

The run as a table. Selecting a row puts that analysis on screen; the selection
follows `s.current` when it changes elsewhere (prev/next), scrolling the row
into view. The visible row count follows the space the layout gives the table.
"""
function sample_table!(pos, s::Session; row_height = 22, header_height = 28)
    table = Table(pos; data = table_data(s.run[]), column_names = TABLE_COLUMNS,
                  column_widths = Float32[40, 140, 170, 110], sortable = false,
                  cell = (; height = row_height, fontsize = 11),
                  header = (; height = header_height, fontsize = 12),
                  max_visible_rows = 20, tellheight = false, valign = :top)
    on(run -> (table.data = table_data(run)), s.run)
    # The cell the layout offers, not the table's own (row-count sized) box.
    on(table.layoutobservables.suggestedbbox) do bb
        n = max(4, floor(Int, (height(bb) - header_height) / row_height))
        table.max_visible_rows[] == n || (table.max_visible_rows = n)
    end
    on(sel -> isnothing(sel) || select!(s, sel.idx), table.selection)
    on(s.current) do i
        table.i_selected[] == i || (table.i_selected = i)
        rows = table.max_visible_rows[]
        offset = table.scroll_offset[]
        (i <= offset || i > offset + rows) && (table.scroll_offset = clamp(i - 1, 0, max(length(s.run[]) - rows, 0)))
    end
    return table
end

"""
Tags the analysis whose group cell was clicked: one button per reference
material of the current method, and a scope choice mirroring KJ's two ways of
adding standards: every analysis sharing the name prefix (grouped under the
prefix), or only this one (grouped under the reference material's name).
"""
struct GroupPicker <: Dialog
    modal::Modal
    session::Session
    row::Base.RefValue{Int}
    all_with_prefix::Observable{Bool}
end

function GroupPicker(fig::Figure, s::Session; max_height = 560)
    modal = Modal(fig; title = "Reference material", min_size = (380, 120),
                  max_size = (380, max_height))
    picker = GroupPicker(modal, s, Ref(0), Observable(true))
    rebuild_on!(picker, s.config)
    return picker
end

"Open the picker for analysis `row`."
function Makie.open!(p::GroupPicker, row::Integer)
    p.row[] = row
    samp = p.session.run[][row]
    p.modal.title = "$(samp.sname)   (now: $(samp.group))"
    return open!(p)
end

function build!(p::GroupPicker, layout)
    s = p.session
    samp = s.run[][p.row[]]
    prefix = name_prefix(samp.sname)
    n = length(analyses_with_prefix(s.run[], prefix))
    scope = GridLayout(layout[1, 1]; halign = :left)
    cb = Checkbox(scope[1, 1]; checked = p.all_with_prefix[])
    on(v -> (p.all_with_prefix[] = v), cb.checked)
    Label(scope[1, 2], "all $n analyses named \"$prefix…\""; fontsize = 12, halign = :left)
    hint!(layout[2, 1], "Grouped by name prefix, or under the reference material's " *
                        "name when only this analysis is tagged.")
    # Two columns: in one, the 18 reference materials of a geochronology method
    # overflow the dialog's maximum height, and the dialog doesn't scroll.
    buttons = GridLayout(layout[3, 1])
    for (i, rm) in enumerate(reference_materials(s.config[].name))
        row, col = fldmod1(i, 2)
        action_button!(buttons[row, col], rm; width = 170, height = 26) do
            tag!(s, p.row[], rm; scope = p.all_with_prefix[] ? :prefix : :single)
            close!(p)
        end
    end
    colgap!(buttons, 6)
    rowgap!(buttons, 3)
    if samp.group != SAMPLE_GROUP
        action_button!(layout[4, 1], "untag (back to \"sample\")"; width = 346, height = 26) do
            untag!(s, p.row[]; scope = p.all_with_prefix[] ? :group : :single)
            close!(p)
        end
    end
    rowgap!(layout, 3)
    return
end

"Open `picker` when a group cell of `table` is clicked."
function group_cell_opens!(table::Table, picker::GroupPicker)
    table.on_cell_click = function (_, row, col, _)
        col == GROUP_COLUMN && checkbounds(Bool, picker.session.run[], row) && open!(picker, row)
        return
    end
    return table
end
