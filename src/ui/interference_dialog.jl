# KJ's `interferences` menu: one section per P/D/d role (its `addInterference`
# targets), with poly- and mono-isotopic corrections (`interferenceType`).
#
# Poly rows follow KJ's derivation: the user picks the channel and
# `channel2proxy` says which isotope it measures, with an explicit proxy asked
# for only when that fails. Every row reports the ratio KJ will multiply by,
# checked against the constants KJ bundles separately, because KJ itself
# validates none of this and a wrong pairing only shows as a wrong number.

"""
The interference corrections of the current method. Widgets the tests drive
are indexed in `menus` / `buttons` / `checkboxes` by `(role, …)` keys, since
the blocks inside a modal are not reachable through `fig.content`.
"""
struct InterferenceDialog <: Dialog
    modal::Modal
    session::Session
    menus::Dict{Tuple, Menu}
    buttons::Dict{Tuple, Button}
    checkboxes::Dict{Tuple, Checkbox}
end

function InterferenceDialog(fig::Figure, s::Session)
    # No backdrop dismissal: a click just outside one of the many dropdowns
    # would otherwise discard the configuration in progress.
    # Tall enough for the dropdowns to open inside it: a Menu's list is
    # clipped to the modal's content area.
    modal = Modal(fig; title = "Interference corrections", min_size = (700, 380),
                  max_size = (760, 660), dismiss_on_backdrop_click = false)
    dialog = InterferenceDialog(modal, s, Dict{Tuple, Menu}(), Dict{Tuple, Button}(),
                                Dict{Tuple, Checkbox}())
    rebuild_on!(dialog, s.config, s.run)
    return dialog
end

"""
Ratio KJ will apply for `spec` and how it compares with the reference
constants, as `(text, kind)` with `kind` one of `:good`, `:bad`, `:unknown`.
"""
function ratio_label(spec::InterferenceSpec)
    isempty(spec.proxy) && return ("proxy unknown", :unknown)
    status, applied, reference = ratio_check(spec.ion, spec.proxy)
    status === :invalid && return ("no ratio for $(spec.ion)/$(spec.proxy)", :bad)
    ratio = "$(spec.ion)/$(spec.proxy) = $(round(applied, sigdigits = 5))"
    status === :ok && return (ratio * "  ✓", :good)
    status === :unchecked && return (ratio * "  (unverified)", :unknown)
    # Report the error the right way round: below 1, the correction is too
    # small by the reciprocal.
    over = applied > reference
    factor = round(over ? applied / reference : reference / applied, sigdigits = 3)
    return (ratio * "  ✗ reference $(round(reference, sigdigits = 5)), correction " *
            "$(factor)× too $(over ? "large" : "small")", :bad)
end

kind_color(kind::Symbol) = kind === :bad ? BAD_COLOR : kind === :good ? GOOD_COLOR : MUTED_COLOR

"A red explanation under a row whose configuration cannot be used as is."
function problem_row!(layout, row, spec, target_channel, chans)
    problem = interference_problem(spec, target_channel, chans)
    isnothing(problem) && return row
    Label(layout[row + 1, 2:5], problem; halign = :left, justification = :left, fontsize = 9,
          color = BAD_COLOR, word_wrap = true, tellwidth = false)
    return row + 1
end

"Rows of one poly correction: the proxy channel, the isotope it measures, the ratio."
function spec_rows!(d::InterferenceDialog, layout, row, role, i, spec::InterferenceSpec, chans)
    s = d.session
    row += 1
    Label(layout[row, 1], "− $(spec.ion) via"; halign = :right, fontsize = 11)
    d.menus[(role, i, :channel)] = choice_menu!(layout[row, 2:4],
            proxy_channel_options(spec.ion, chans), spec.channel; fontsize = 10,
            searchable = true, prompt = "choose a channel…") do channel
        # Re-derive the proxy, as KJ does on every channel choice.
        replace_interference!(s, role, i, InterferenceSpec(spec.ion; channel))
    end
    d.buttons[(role, i)] = action_button!(() -> remove_interference!(s, role, i),
                                          layout[row, 5], "remove"; width = 70, height = 24,
                                          fontsize = 10)
    if !isempty(spec.channel) && isempty(spec.proxy)
        # KJ's `setInterferenceProxy`: the channel name does not say which
        # isotope it measures, so the user does.
        row += 1
        Label(layout[row, 1], "measures"; halign = :right, fontsize = 10)
        d.menus[(role, i, :proxy)] = choice_menu!(layout[row, 2:4], proxy_candidates(spec.ion),
                nothing; fontsize = 10, prompt = "which isotope?") do iso
            replace_interference!(s, role, i, InterferenceSpec(spec.ion, iso, spec.channel))
        end
    elseif !isempty(spec.proxy)
        row += 1
        text, kind = ratio_label(spec)
        Label(layout[row, 2:5], "measures $(spec.proxy):  " * text; halign = :left, fontsize = 9,
              color = kind_color(kind), tellwidth = false)
    end
    return problem_row!(layout, row, spec, role_channel(s, role), chans)
end

"""
Rows of one mono correction: the interfering channel X, the metal/oxide pair Y
and YO its production rate is inferred from, and the groups it is calibrated on.
"""
function spec_rows!(d::InterferenceDialog, layout, row, role, i, spec::MonoInterferenceSpec,
                    chans; groups_per_row = 4)
    s = d.session
    row += 1
    Label(layout[row, 1], "− mono"; halign = :right, fontsize = 11)
    for (col, (field, prompt)) in enumerate(((:channel, "X (interfering)"), (:metal, "Y (metal)"),
                                             (:oxide, "YO (oxide)")))
        d.menus[(role, i, field)] = choice_menu!(layout[row, col + 1], chans,
                getfield(spec, field); fontsize = 9, searchable = true, prompt,
                width = 165) do channel
            fields = (; channel = spec.channel, metal = spec.metal, oxide = spec.oxide,
                      standards = spec.standards)
            replace_interference!(s, role, i,
                                  MonoInterferenceSpec(; merge(fields, NamedTuple{(field,)}((channel,)))...))
        end
    end
    d.buttons[(role, i)] = action_button!(() -> remove_interference!(s, role, i),
                                          layout[row, 5], "remove"; width = 70, height = 24,
                                          fontsize = 10)
    row += 1
    Label(layout[row, 2:5], "correction is X × YO / Y, calibrated on:"; halign = :left,
          fontsize = 9, color = MUTED_COLOR, tellwidth = false)
    row += 1
    names = groups(s)
    if isempty(names)
        Label(layout[row, 2:5], "tag reference-material groups first"; halign = :left,
              fontsize = 9, color = MUTED_COLOR, tellwidth = false)
    else
        picker = GridLayout(layout[row, 2:5]; halign = :left)
        for (k, group) in enumerate(names)
            r, c = fldmod1(k, groups_per_row)
            box = Checkbox(picker[r, 2c - 1]; checked = group in spec.standards)
            d.checkboxes[(role, i, group)] = box
            Label(picker[r, 2c], group; fontsize = 9, halign = :left)
            on(box.checked) do checked
                standards = checked ? union(spec.standards, [group]) : setdiff(spec.standards, [group])
                replace_interference!(s, role, i,
                    MonoInterferenceSpec(spec.channel, spec.metal, spec.oxide, standards))
            end
        end
        colgap!(picker, 4)
    end
    return problem_row!(layout, row, spec, role_channel(s, role), chans)
end

"The controls ending a role's section: a menu of interfering isotopes and a mono button."
function add_controls!(d::InterferenceDialog, layout, row, role, target)
    s = d.session
    known = interference_candidates(target)
    configured = Set(spec.ion for spec in interference_specs(s, role) if spec isa InterferenceSpec)
    available = filter(!in(configured), known)
    row += 1
    Label(layout[row, 1], "add:"; halign = :right, fontsize = 10)
    if isempty(available)
        mass = nuclide_mass(target)
        note = !isempty(known) ? "all known interferences configured" :
               isnothing(mass) ? "nothing interferes with $target" :
               "nothing interferes at mass $mass"
        Label(layout[row, 2:3], note; halign = :left, fontsize = 9, color = MUTED_COLOR,
              tellwidth = false)
    else
        d.menus[(role, :add)] = choice_menu!(ion -> add_interference!(s, role, ion),
                                             layout[row, 2:3], available, nothing; fontsize = 10,
                                             prompt = "interfering isotope…")
    end
    # Mono interferences are oxides, so `TUIgetInterferences` never lists them.
    d.buttons[(role, :mono)] = action_button!(() -> add_mono_interference!(s, role),
                                              layout[row, 4], "+ mono"; width = 80, height = 24,
                                              fontsize = 10)
    return row
end

function build!(d::InterferenceDialog, layout)
    empty!(d.menus)
    empty!(d.buttons)
    empty!(d.checkboxes)
    s = d.session
    chans = channels(s)
    row = 0
    for role in ISOTOPE_ROLES
        target = role_target(s, role)
        isempty(target) && continue
        row += 1
        Label(layout[row, 1:5], "$role: $target measured on $(role_channel(s, role))";
              halign = :left, fontsize = 12, font = :bold, tellwidth = false)
        for (i, spec) in enumerate(interference_specs(s, role))
            row = spec_rows!(d, layout, row, role, i, spec, chans)
        end
        row = add_controls!(d, layout, row, role, target)
    end
    row == 0 && hint!(layout[1, 1], "Load data and choose a decay system first. Concentration " *
                                    "mode has no interference corrections."; fontsize = 12)
    colgap!(layout, 8)
    rowgap!(layout, 4)
    return
end
