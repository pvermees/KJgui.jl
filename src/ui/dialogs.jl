# The dashboard's dialogs, one per KJ TUI menu they replace. Each is a
# `Dialog`: its content is a function of the state it shows, rebuilt when that
# state changes.

const ROLE_LABELS = Dict(:standard => "fractionation", :massbias => "mass bias", :none => "none")
const ROLE_OF_LABEL = Dict(v => k for (k, v) in ROLE_LABELS)

"""
KJ's `method` menu: the decay system (or concentrations), the channel and proxy
isotope of each role, or the internal standard. Edits go to a draft that Apply
commits in one step.
"""
struct MethodDialog <: Dialog
    modal::Modal
    session::Session
    draft::Observable{MethodConfig}
end

function MethodDialog(fig::Figure, s::Session)
    modal = Modal(fig; title = "Method", min_size = (640, 320), dismiss_on_backdrop_click = false)
    dialog = MethodDialog(modal, s, Observable(s.config[]))
    rebuild_on!(dialog, dialog.draft)
    return dialog
end

function Makie.open!(d::MethodDialog)
    d.draft[] = d.session.config[]
    rebuild!(d)
    open!(d.modal)
    return d
end

"Switch the draft to decay system `name`, suggesting its channels."
choose_method!(d::MethodDialog, name::AbstractString) =
    d.draft[] = with(d.draft[]; name = String(name), proxies = NO_CHANNELS,
                     channels = suggest_channels(name, channels(d.session)))

"Commit the draft: as `set_method!`, then the draft's channels and settings."
function apply!(d::MethodDialog)
    s, draft = d.session, d.draft[]
    draft.name == s.config[].name || set_method!(s, draft.name)
    s.config[] = with(draft; groups = s.config[].groups, roles = s.config[].roles,
                      interferences = s.config[].interferences)
    return close!(d)
end

function build!(d::MethodDialog, layout)
    draft = d.draft[]
    names = [method_names(); CONCENTRATION]
    list = GridLayout(layout[1, 1]; valign = :top)
    for (i, name) in enumerate(names)
        color = name == draft.name ? RGBf(0.78, 0.86, 0.84) : RGBf(0.95, 0.95, 0.95)
        action_button!(() -> choose_method!(d, name), list[i, 1], name;
                       width = 120, height = 28, buttoncolor = color)
    end
    rowgap!(list, 3)
    pane = GridLayout(layout[1, 2]; valign = :top)
    is_concentration(draft) ? internal_standard_rows!(d, pane) : role_rows!(d, pane)
    footer = GridLayout(layout[2, 1:2]; halign = :right)
    action_button!(() -> close!(d), footer[1, 1], "Cancel"; width = 80)
    apply = action_button!(() -> apply!(d), footer[1, 2], "Apply"; width = 80)
    apply.blockscene.visible[] = !isnothing(build_method(draft, d.session.run[])) ||
                                 isempty(d.session.run[])
    colgap!(layout, 16)
    return
end

"Channel and proxy isotope of P, D and d (KJ's `columns` and `setProxies` steps)."
function role_rows!(d::MethodDialog, pane)
    draft = d.draft[]
    chans = channels(d.session)
    ions = KJ.default_ions(draft.name)
    for (row, role) in enumerate(ISOTOPE_ROLES)
        Label(pane[row, 1], "$role = $(ions[role])"; font = :bold, halign = :right)
        choice_menu!(pane[row, 2], chans, draft.channels[role]; width = 200, searchable = true,
                     prompt = "channel…") do channel
            d.draft[] = with(d.draft[]; channels = set_role(d.draft[].channels, role, channel),
                             proxies = set_role(d.draft[].proxies, role, ""))
        end
        Label(pane[row, 3], "measured as"; fontsize = 11, color = MUTED_COLOR, halign = :right)
        element = KJ.channel2element(ions[role])
        choice_menu!(pane[row, 4], isotopes(element), proxy(draft, role); width = 90) do iso
            d.draft[] = with(d.draft[]; proxies = set_role(d.draft[].proxies, role, iso))
        end
    end
    hint!(pane[4, 1:4], "\"measured as\" is the isotope the channel actually counts, read " *
                        "off the channel name. Override it when the name has no mass number, " *
                        "or when a proxy isotope stands in (e.g. Hf178 for Hf177).")
    colgap!(pane, 8)
    rowgap!(pane, 6)
    return
end

"""
Internal standard for concentrations (KJ's `internal`, `mineral` and
`stoichiometry` steps): its channel, and its concentration in the unknowns,
from a mineral's stoichiometry or typed in wt%.
"""
function internal_standard_rows!(d::MethodDialog, pane)
    draft = d.draft[]
    Label(pane[1, 1], "internal standard"; font = :bold, halign = :right)
    choice_menu!(pane[1, 2], channels(d.session), draft.internal; width = 200,
                 searchable = true, prompt = "channel…") do channel
        d.draft[] = with(d.draft[]; internal = channel, internal_concentration = NaN)
    end
    if !isempty(draft.internal)
        minerals = minerals_for(draft.internal)
        Label(pane[2, 1], "in mineral"; halign = :right)
        choice_menu!(pane[2, 2], [minerals; "other (wt%)"], nothing; width = 200,
                     prompt = "stoichiometry from…") do mineral
            mineral in minerals || return
            d.draft[] = with(d.draft[]; internal_concentration =
                             stoichiometric_concentration(mineral, d.draft[].internal))
        end
        Label(pane[3, 1], "concentration [wt%]"; halign = :right)
        wt = draft.internal_concentration / 1e4
        box = Textbox(pane[3, 2]; width = 200, placeholder = "e.g. 39.36",
                      stored_string = isnan(wt) ? nothing : string(round(wt; sigdigits = 6)),
                      validator = Float64)
        on(box.stored_string) do str
            value = parse(Float64, str) * 1e4
            value == d.draft[].internal_concentration ||
                (d.draft[] = with(d.draft[]; internal_concentration = value))
        end
    end
    hint!(pane[4, 1:2], "The reference glasses calibrate the sensitivities; the internal " *
                        "standard's known concentration in the unknowns turns their count " *
                        "ratios into concentrations.")
    colgap!(pane, 8)
    rowgap!(pane, 6)
    return
end

"""
Reference materials and roles of the tagged groups (KJ's `fractionation`,
`bias` and `glass` menus): which material each group is, and whether it
calibrates fractionation, mass bias, or neither.
"""
struct ReferencesDialog <: Dialog
    modal::Modal
    session::Session
end

function ReferencesDialog(fig::Figure, s::Session)
    # Tall enough for the role lists to open inside the dialog: a Menu's list
    # is clipped to the modal's content area.
    dialog = ReferencesDialog(Modal(fig; title = "References", min_size = (520, 300)), s)
    rebuild_on!(dialog, lift(cfg -> (cfg.name, keys(cfg.groups)), s.config;
                             ignore_equal_values = true))
    return dialog
end

function build!(d::ReferencesDialog, layout)
    s = d.session
    cfg = s.config[]
    names = groups(s)
    if isempty(names)
        hint!(layout[1, 1:4], "No reference materials yet. Click an analysis' group cell in " *
                              "the table to tag it."; fontsize = 12)
        return
    end
    show_roles = !is_concentration(cfg)
    for (col, title) in enumerate(["group", "analyses", "reference material",
                                   show_roles ? "used for" : ""])
        Label(layout[1, col], title; font = :bold, fontsize = 11, halign = :left)
    end
    rms = reference_materials(cfg.name)
    for (row, g) in enumerate(names)
        Label(layout[row + 1, 1], g; halign = :left)
        Label(layout[row + 1, 2], string(count(samp -> samp.group == g, s.run[]));
              halign = :left)
        choice_menu!(rm -> set_reference!(s, g, rm), layout[row + 1, 3], rms, cfg.groups[g];
                     width = 150, searchable = true)
        show_roles || continue
        choice_menu!(layout[row + 1, 4], [ROLE_LABELS[r] for r in GROUP_ROLES],
                     ROLE_LABELS[group_role(cfg, g)]; width = 120) do label
            set_role!(s, g, ROLE_OF_LABEL[label])
        end
    end
    show_roles && hint!(layout[length(names) + 2, 1:4],
        "Fractionation standards anchor the drift and down-hole fractionation fit; mass-bias " *
        "standards calibrate the d/D isotope ratio. Glasses default to neither.")
    colgap!(layout, 12)
    rowgap!(layout, 4)
    return
end

"Which channels the count-rate plot shows, and which it draws thicker."
struct ChannelsDialog <: Dialog
    modal::Modal
    session::Session
    signals::SignalPanel
end

function ChannelsDialog(fig::Figure, s::Session, signals::SignalPanel)
    modal = Modal(fig; title = "Channels", min_size = (320, 160), max_size = (360, 640))
    return ChannelsDialog(modal, s, signals)
end

"Add `channel` to, or remove it from, the channel list `obs`."
toggle!(obs::Observable{Vector{String}}, channel, on::Bool) =
    obs[] = on ? union(obs[], [channel]) : setdiff(obs[], [channel])

function build!(d::ChannelsDialog, layout)
    Label(layout[1, 1], "channel"; font = :bold, fontsize = 11, halign = :left)
    Label(layout[1, 2], "show"; font = :bold, fontsize = 11)
    Label(layout[1, 3], "thick"; font = :bold, fontsize = 11)
    for (row, channel) in enumerate(channels(d.session))
        Label(layout[row + 1, 1], channel; fontsize = 11, halign = :left)
        show = Checkbox(layout[row + 1, 2]; checked = channel in d.signals.shown[])
        on(v -> toggle!(d.signals.shown, channel, v), show.checked)
        thick = Checkbox(layout[row + 1, 3]; checked = channel in d.signals.highlighted[])
        on(v -> toggle!(d.signals.highlighted, channel, v), thick.checked)
    end
    rowgap!(layout, 2)
    colgap!(layout, 12)
    return
end

"""
Choose the numerators and the denominator of a new ratio plot. Defaults to the
method's P and d over D, the two ratios of the isochron.
"""
struct AddRatioDialog <: Dialog
    modal::Modal
    session::Session
    ratios::RatioPanel
    numerators::Observable{Vector{String}}
    denominator::Observable{String}
end

function AddRatioDialog(fig::Figure, s::Session, ratios::RatioPanel)
    modal = Modal(fig; title = "Add ratio plot", min_size = (320, 160), max_size = (360, 640))
    return AddRatioDialog(modal, s, ratios, Observable(String[]), Observable(""))
end

function Makie.open!(d::AddRatioDialog)
    chans = d.session.config[].channels
    d.numerators[] = filter(!isempty, [chans.P, chans.d])
    d.denominator[] = chans.D
    rebuild!(d)
    open!(d.modal)
    return d
end

function build!(d::AddRatioDialog, layout)
    Label(layout[1, 1], "channel"; font = :bold, fontsize = 11, halign = :left)
    Label(layout[1, 2], "numerator"; font = :bold, fontsize = 11)
    Label(layout[1, 3], "denominator"; font = :bold, fontsize = 11)
    den_boxes = Checkbox[]
    for (row, channel) in enumerate(channels(d.session))
        Label(layout[row + 1, 1], channel; fontsize = 11, halign = :left)
        num = Checkbox(layout[row + 1, 2]; checked = channel in d.numerators[])
        on(v -> toggle!(d.numerators, channel, v), num.checked)
        den = Checkbox(layout[row + 1, 3]; checked = channel == d.denominator[])
        push!(den_boxes, den)
        on(den.checked) do v
            v || return
            d.denominator[] = channel
            for other in den_boxes
                other === den || (other.checked = false)
            end
        end
    end
    n = length(channels(d.session))
    footer = GridLayout(layout[n + 2, 1:3]; halign = :right)
    action_button!(() -> close!(d), footer[1, 1], "Cancel"; width = 80)
    action_button!(footer[1, 2], "Add"; width = 80) do
        nums = filter(!=(d.denominator[]), d.numerators[])
        (isempty(nums) || isempty(d.denominator[])) && return
        add_ratio!(d.ratios, RatioDef(nums, d.denominator[]))
        close!(d)
    end
    rowgap!(layout, 2)
    colgap!(layout, 12)
    return
end

"""
KJ's `options` menu: polynomial orders of the blank, drift and down-hole
fractionation fits, and the pulse/analog cutoff. Changes apply immediately.
"""
struct OptionsDialog <: Dialog
    modal::Modal
    session::Session
end

OptionsDialog(fig::Figure, s::Session) =
    OptionsDialog(Modal(fig; title = "Options", min_size = (400, 360)), s)

function build!(d::OptionsDialog, layout)
    s, cfg = d.session, d.session.config[]
    orders = (("blank order", :nblank, -1:4), ("drift order", :ndrift, 1:4),
              ("down-hole order", :ndown, 0:4))
    for (row, (title, field, range)) in enumerate(orders)
        Label(layout[row, 1], title; halign = :right)
        choice_menu!(layout[row, 2], collect(range), getfield(cfg, field); width = 80) do n
            set_options!(s; field => n)
        end
    end
    Label(layout[4, 1], "P/A cutoff [cps]"; halign = :right)
    box = Textbox(layout[4, 2]; width = 120, stored_string = string(cfg.PAcutoff),
                  validator = Float64)
    on(str -> set_options!(s; PAcutoff = parse(Float64, str)), box.stored_string)
    hint!(layout[5, 1:2], "A negative blank order fits the blank piecewise-linearly. The " *
                          "pulse/analog cutoff (Inf = none) splits analyses by their maximum " *
                          "signal so KJ can intercalibrate the two detector modes. Concentration " *
                          "mode only uses the blank order.")
    colgap!(layout, 10)
    rowgap!(layout, 6)
    return
end

"""
Asks for the instrument file format after a folder is picked (KJ's `format`
menu), then loads the folder in it. `.csv` files can be Agilent or
ThermoFisher, so the folder alone does not tell; the last format used is
marked.
"""
struct FormatDialog <: Dialog
    modal::Modal
    session::Session
    folder::Base.RefValue{String}
end

FormatDialog(fig::Figure, s::Session) =
    FormatDialog(Modal(fig; title = "Data format", min_size = (360, 90)), s, Ref(""))

"Ask for the format of the files in `folder`."
Makie.open!(d::FormatDialog, folder::AbstractString) = (d.folder[] = folder; open!(d))

function build!(d::FormatDialog, layout)
    s, folder = d.session, d.folder[]
    Label(layout[1, 1:length(DATA_FORMATS)], "Format of the files in $(basename(rstrip(folder, ['/', '\\'])))";
          halign = :left, tellwidth = false)
    for (i, format) in enumerate(DATA_FORMATS)
        button = Button(layout[2, i]; label = format, width = 110,
                        font = format == s.format[] ? :bold : :regular)
        on(_ -> (close!(d); load!(s, folder; format)), button.clicks)
    end
    rowgap!(layout, 10)
    return
end

"""
Shown while `KJ.process!` runs: the modal's backdrop stops all input, since the
fit writes the outlier flags the plots draw, and the spinner sits above it.
There is nothing to close, so it has no header.
"""
function processing_modal!(fig::Figure, busy::Observable{Bool})
    modal = Modal(fig; header_height = 0, contentpadding = 18, min_size = (230, 76),
                  max_size = (230, 76), dismiss_on_backdrop_click = false, dismiss_on_escape = false)
    spinner = Ref{Makie.Spinner}()
    replace_content!(modal) do sf
        spinner[] = Makie.Spinner(sf.layout[1, 1]; message = "Processing…", fontsize = 16)
    end
    on(busy) do b
        spinner[].running = b
        b ? open!(modal) : close!(modal)
    end
    return modal
end
