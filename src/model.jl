# The reduction state the dashboard edits, kept free of widgets so the science
# can be driven and tested without a window. It plays the role of the `ctrl`
# dictionary in KJ's TUI: the loaded `run`, the `method` built from what the
# user configured, and the `fit` that `KJ.process!` returns.

"Pseudo decay-system name that selects KJ's concentration (`Cmethod`) workflow."
const CONCENTRATION = "Concentration"

"Instrument file formats `KJ.load` reads."
const DATA_FORMATS = ["Agilent", "ThermoFisher", "FIN2"]

"Group label KJ gives every analysis that is not a reference material."
const SAMPLE_GROUP = "sample"

"The three isotope roles of a geochronology method, in the order KJ lists them."
const ISOTOPE_ROLES = (:P, :D, :d)

const RoleChannels = NamedTuple{ISOTOPE_ROLES, NTuple{3, String}}
const NO_CHANNELS = RoleChannels(("", "", ""))

"`channels` with `role` set to `value`."
set_role(channels::RoleChannels, role::Symbol, value::AbstractString) =
    RoleChannels(ntuple(i -> ISOTOPE_ROLES[i] === role ? String(value) : channels[i], 3))

"""
What a group of reference-material analyses is used for:

* `:standard`: fractionation standard (`Gmethod.standards`), KJ's `fractionation` menu
* `:massbias`: mass-bias standard (`Gmethod.bias.standards`), KJ's `bias` menu
* `:none`: tagged with a reference material but left out of both fits, e.g. a
  glass only used to calibrate a mono-isotopic interference
"""
const GROUP_ROLES = (:standard, :massbias, :none)

"""
Everything the user configures about the reduction, as one immutable value.

The dashboard replaces it wholesale (see [`with`](@ref)), so the method is
rebuilt exactly once per edit and there are no half-applied states to guard
against.

* `name`: decay system (`"Lu-Hf"`, …) or [`CONCENTRATION`](@ref)
* `channels`, `proxies`: channel and proxy isotope per role; an empty proxy
  means "derive it from the channel name", as `KJ.channel2proxy` does
* `internal`, `internal_concentration`: concentration mode's internal standard
  channel and its concentration in ppm (`NaN` until set)
* `groups`: group label → reference material, i.e. `KJmethod.groups`
* `roles`: group label → one of [`GROUP_ROLES`](@ref); unset groups take
  [`default_role`](@ref)
* `interferences`: role → configured interference corrections
* `nblank`, `ndrift`, `ndown`, `PAcutoff`: KJ's `options` menu
"""
Base.@kwdef struct MethodConfig
    name::String = "Lu-Hf"
    channels::RoleChannels = NO_CHANNELS
    proxies::RoleChannels = NO_CHANNELS
    internal::String = ""
    internal_concentration::Float64 = NaN
    groups::Dict{String, String} = Dict{String, String}()
    roles::Dict{String, Symbol} = Dict{String, Symbol}()
    interferences::Dict{Symbol, Vector{AbstractInterferenceSpec}} =
        Dict{Symbol, Vector{AbstractInterferenceSpec}}()
    nblank::Int = 2
    ndrift::Int = 2
    ndown::Int = 1
    PAcutoff::Float64 = Inf
end

"A copy of `cfg` with the given fields replaced."
with(cfg::MethodConfig; kwargs...) =
    MethodConfig(; (f => get(kwargs, f, getfield(cfg, f)) for f in fieldnames(MethodConfig))...)

is_concentration(cfg::MethodConfig) = cfg.name == CONCENTRATION

"Decay systems KJ knows, in its own order."
method_names() = collect(KJ._KJ["methods"].names)

"Isotopes of `element` KJ knows, e.g. `\"Hf\"` → `[\"Hf174\", …, \"Hf180\"]`."
isotopes(element::AbstractString) = KJ.getIsotopes(element)

"""
Reference materials offered for `method_name`.

Geochronology lists the decay system's isotopic reference materials followed by
the reference glasses, which every system needs as mass-bias and interference
standards (KJ's TUI reaches them through its `glass` menu). Concentration mode
offers the glasses only.
"""
function reference_materials(method_name::AbstractString)
    glasses = collect(KJ._KJ["glass"].names)
    method_name == CONCENTRATION && return glasses
    haskey(KJ._KJ["refmat"], method_name) || return glasses
    refmats = collect(KJ._KJ["refmat"][method_name].names)
    return [refmats; filter(!in(refmats), glasses)]
end

"""
Whether `rm` names a reference glass.

`NIST612` is both a Lu-Hf isotopic reference material and a glass, and the name
alone cannot tell which sense is meant, so this only picks a *default* role,
where erring towards `:none` is safe: KJ's own Lu-Hf workflow uses NIST612 as a
mass-bias standard, not a fractionation one.
"""
is_reference_glass(rm::AbstractString) = rm in KJ._KJ["glass"].names

"Role of a group the user has not assigned one to."
default_role(rm::AbstractString) = is_reference_glass(rm) ? :none : :standard

group_role(cfg::MethodConfig, group::AbstractString) =
    get(cfg.roles, group, default_role(get(cfg.groups, group, "")))

groups_with_role(cfg::MethodConfig, role::Symbol) =
    Set{String}(g for g in keys(cfg.groups) if group_role(cfg, g) === role)

"""
Channels for the P/D/d roles of `method_name`.

Tries an exact isotope match, then the first unused channel of the same element,
then any unused channel. Never reuses a channel: two roles on one channel would
collapse the ratio plots and the isochron.
"""
function suggest_channels(method_name::AbstractString, channels::AbstractVector{<:AbstractString})
    method_name == CONCENTRATION && return NO_CHANNELS
    ions = KJ.default_ions(method_name)
    used = Int[]
    function pick(ion)
        element = KJ.channel2element(ion)
        for matches in (c -> occursin(ion, c),
                        c -> !isnothing(element) && startswith(c, element),
                        c -> true)
            i = findfirst(j -> !(j in used) && matches(channels[j]), eachindex(channels))
            isnothing(i) && continue
            push!(used, i)
            return String(channels[i])
        end
        return ""
    end
    return RoleChannels((pick(ions.P), pick(ions.D), pick(ions.d)))
end

"Proxy isotope of `role`: the user's override, else what KJ reads off the channel name."
function proxy(cfg::MethodConfig, role::Symbol)
    isempty(cfg.proxies[role]) || return cfg.proxies[role]
    return something(KJ.channel2proxy(cfg.channels[role]), KJ.default_ions(cfg.name)[role])
end

"`(channel, concentration)` as `KJ.Cmethod` expects it; `nothing` for what is unset."
internal_standard(cfg::MethodConfig) =
    isempty(cfg.internal) ? (nothing, nothing) :
    (cfg.internal, isnan(cfg.internal_concentration) ? nothing : cfg.internal_concentration)

"""
The `KJ.KJmethod` that `cfg` describes for `run`, or `nothing` while it is
incomplete (no data, or a geochronology role without a channel).

Mass-bias groups go through `KJ.Calibration!`, which calibrates the d/D ratio,
the same pairing KJ's TUI sets up from its `bias` menu.
"""
function build_method(cfg::MethodConfig, run::AbstractVector{KJ.Sample})
    isempty(run) && return nothing
    if is_concentration(cfg)
        return KJ.Cmethod(run; groups = copy(cfg.groups), internal = internal_standard(cfg),
                          nblank = cfg.nblank)
    end
    any(isempty, cfg.channels) && return nothing
    ions = KJ.default_ions(cfg.name)
    pairing(role) = KJ.Pairing(ion = ions[role], proxy = proxy(cfg, role),
                               channel = cfg.channels[role])
    method = KJ.Gmethod(name = cfg.name, groups = copy(cfg.groups),
                        standards = groups_with_role(cfg, :standard),
                        P = pairing(:P), D = pairing(:D), d = pairing(:d),
                        nblank = cfg.nblank, ndrift = cfg.ndrift, ndown = cfg.ndown,
                        PAcutoff = cfg.PAcutoff)
    channels = KJ.getChannels(run)
    for role in ISOTOPE_ROLES
        apply_interferences!(getfield(method, role),
                             get(cfg.interferences, role, AbstractInterferenceSpec[]), channels)
    end
    massbias = groups_with_role(cfg, :massbias)
    isempty(massbias) || KJ.Calibration!(method; standards = massbias)
    return method
end

"A message for the status bar: `level` is `:info`, `:warn` or `:error`."
struct Status
    level::Symbol
    message::String
end

"""
    Session(; format = "Agilent", config = MethodConfig())

The dashboard's model: observables for the loaded run, the configuration, the
method built from it, the fit, and the analysis on screen.

* `run` is replaced by [`load!`](@ref) and notified whenever analyses are
  relabelled, since the table and the method both read the group labels
* `method` follows `config` and `run`; any change to it drops `fit`, which
  belongs to the method it was computed with
* `sample` follows `run` and `current`, and is notified after in-place edits
  to the analysis on screen (windows, t0, outliers)
* `busy` is true while `KJ.process!` runs on a worker thread
"""
struct Session
    run::Observable{Vector{KJ.Sample}}
    folder::Observable{String}
    format::Observable{String}
    config::Observable{MethodConfig}
    method::Observable{Union{Nothing, KJ.KJmethod}}
    fit::Observable{Union{Nothing, KJ.KJfit}}
    current::Observable{Int}
    sample::Observable{Union{Nothing, KJ.Sample}}
    busy::Observable{Bool}
    status::Observable{Status}
end

function Session(; format::AbstractString = "Agilent", config::MethodConfig = MethodConfig())
    s = Session(Observable(KJ.Sample[]), Observable(""), Observable(String(format)),
                Observable(config), Observable{Union{Nothing, KJ.KJmethod}}(nothing),
                Observable{Union{Nothing, KJ.KJfit}}(nothing), Observable(0),
                Observable{Union{Nothing, KJ.Sample}}(nothing), Observable(false),
                Observable(Status(:info, "Load a data folder to start.")))
    onany(s.config, s.run) do cfg, run
        # A fit belongs to the method it was computed with. Drop it before
        # publishing the new method, so no listener ever sees the new method
        # paired with the old fit.
        if !isnothing(s.fit[])
            s.fit[] = nothing
            s.status[] = Status(:info, "The method changed: Process again to update the fit.")
        end
        s.method[] = build_method(cfg, run)
        return
    end
    onany(s.run, s.current) do run, i
        s.sample[] = checkbounds(Bool, run, i) ? run[i] : nothing
        return
    end
    return s
end

channels(s::Session) = isempty(s.run[]) ? String[] : KJ.getChannels(s.run[])

"Show `message` in the status bar and the log."
function report!(s::Session, level::Symbol, message::AbstractString)
    level === :error ? (@error message) : level === :warn ? (@warn message) : (@info message)
    s.status[] = Status(level, message)
    return
end

"Replace the configuration with `cfg` updated by `kwargs`."
configure!(s::Session; kwargs...) = (s.config[] = with(s.config[]; kwargs...); s)

"""
`cfg` adapted to a newly loaded `run`: role channels that do not exist in it are
re-suggested, and group assignments are dropped since `KJ.load` labels every
analysis `"sample"`.
"""
function adapt(cfg::MethodConfig, run::AbstractVector{KJ.Sample})
    chans = isempty(run) ? String[] : KJ.getChannels(run)
    keep = all(c -> c in chans, cfg.channels)
    return with(cfg; channels = keep ? cfg.channels : suggest_channels(cfg.name, chans),
                proxies = keep ? cfg.proxies : NO_CHANNELS,
                internal = cfg.internal in chans ? cfg.internal : "",
                groups = Dict{String, String}(), roles = Dict{String, Symbol}())
end

"Whether `folder` holds FIN2 files, the one format with its own extension."
is_fin2(folder::AbstractString) = any(endswith(".FIN"), readdir(folder))

"""
Guess the file format of the instrument files in `folder`: FIN2 has its own
extension, while `.csv` can be Agilent or ThermoFisher, in which case `current`
is kept.
"""
infer_format(folder::AbstractString, current::AbstractString) =
    is_fin2(folder) ? "FIN2" : current

"""
Where the instrument files may be when `folder` has none that `KJ.load` can
read: a sentence naming the subfolders that hold files with `format`'s
extension (KJ only reads the folder itself), or `""` if there are none.
"""
function subfolder_hint(folder::AbstractString, format::AbstractString)
    ext = KJ.getExt(format)
    subs = filter(readdir(folder)) do name
        path = joinpath(folder, name)
        return isdir(path) && any(contains(ext), readdir(path))
    end
    isempty(subs) && return ""
    return " Its subfolder$(length(subs) > 1 ? "s" : "") " * join(subs, ", ") *
           " hold$(length(subs) > 1 ? "" : "s") $ext files: load $(length(subs) > 1 ? "one of those" : "that") instead."
end

"""
    load!(s, folder; format)

Read every instrument file in `folder`, as KJ's `loadICPdir` step does. A
failure (usually the wrong format, or the data in a subfolder) is reported in
the status bar and leaves the previous run in place.
"""
function load!(s::Session, folder::AbstractString; format::AbstractString = s.format[])
    isdir(folder) || return report!(s, :error, "Not a folder: $folder")
    format = infer_format(folder, format)
    run = try
        KJ.load(folder; format = format)
    catch err
        return report!(s, :error, "Could not read $folder as $format: " * sprint(showerror, err) *
                                  subfolder_hint(folder, format))
    end
    isempty(run) && return report!(s, :warn, "No $format files in $folder")
    s.format[] = format
    s.folder[] = folder
    s.config[] = adapt(s.config[], run)
    s.run[] = run
    s.current[] = 1
    report!(s, :info, "Loaded $(length(run)) analyses from $(basename(rstrip(folder, '/')))")
    return
end

"""
    update!(s)

Read the loaded folder again for analyses added since (KJ's `refresh`). The
analyses already loaded keep their windows, outliers and groups; a new one
joins the group named for its prefix if there is one. The fit is dropped,
since it does not cover the new analyses.
"""
function update!(s::Session)
    folder = s.folder[]
    isempty(folder) && return report!(s, :warn, "Load a data folder first.")
    run = try
        KJ.load(folder; format = s.format[])
    catch err
        return report!(s, :error, "Could not read $folder again: " * sprint(showerror, err))
    end
    loaded = Dict((samp.sname, samp.datetime) => samp for samp in s.run[])
    groups = s.config[].groups
    added = 0
    for (i, samp) in enumerate(run)
        old = get(loaded, (samp.sname, samp.datetime), nothing)
        if isnothing(old)
            added += 1
            prefix = name_prefix(samp.sname)
            haskey(groups, prefix) && (samp.group = prefix)
        else
            run[i] = old
        end
    end
    on_screen = s.sample[]
    s.run[] = run
    i = findfirst(x -> x === on_screen, run)
    s.current[] = isnothing(i) ? 1 : i
    return report!(s, :info, added == 0 ? "No new analyses in $(basename(rstrip(folder, '/')))." :
                             "Added $added new analys$(added == 1 ? "is" : "es").")
end

"Forget the data, the configuration and the fit (KJ's `clear`)."
function clear!(s::Session)
    s.config[] = MethodConfig(name = s.config[].name)
    s.run[] = KJ.Sample[]
    s.folder[] = ""
    s.current[] = 0
    report!(s, :info, "Cleared. Load a data folder to start.")
    return
end

select!(s::Session, i::Integer) = (checkbounds(Bool, s.run[], i) && (s.current[] = i); s)

"Show the analysis `delta` positions away, wrapping around the run."
step!(s::Session, delta::Integer) =
    isempty(s.run[]) ? s : select!(s, mod1(max(s.current[], 1) + delta, length(s.run[])))

"""
Switch decay system (or to [`CONCENTRATION`](@ref)). Role channels are suggested
afresh for the new system and proxy overrides dropped; group assignments whose
reference material the new method does not know are dropped too.
"""
function set_method!(s::Session, name::AbstractString)
    cfg = s.config[]
    rms = reference_materials(name)
    groups = filter(((g, rm),) -> rm in rms, cfg.groups)
    s.config[] = with(cfg; name = String(name), channels = suggest_channels(name, channels(s)),
                      proxies = NO_CHANNELS, groups = groups,
                      roles = filter(((g, _),) -> haskey(groups, g), cfg.roles))
    return s
end

"Set the role channels and proxy overrides (an empty proxy derives it from the channel)."
set_channels!(s::Session, chans::RoleChannels, proxies::RoleChannels = NO_CHANNELS) =
    configure!(s; channels = chans, proxies = proxies)

"Concentration mode's internal standard: a channel and its concentration in ppm."
set_internal_standard!(s::Session, channel::AbstractString, concentration::Real) =
    configure!(s; internal = String(channel), internal_concentration = Float64(concentration))

"""
Concentration (ppm) of the element `channel` measures in `mineral`, from KJ's
stoichiometry table, or `nothing` when the table has no entry. This is the TUI's
`mineral` step; its `stoichiometry` step takes wt% instead (`1 wt% = 10⁴ ppm`).
"""
function stoichiometric_concentration(mineral::AbstractString, channel::AbstractString)
    element = KJ.channel2element(channel)
    isnothing(element) && return nothing
    composition = KJ.get(KJ._KJ["stoichiometry"], mineral)   # wt% of the elements it has
    return element in names(composition) ? composition[element] * 1e4 : nothing
end

"Minerals in KJ's stoichiometry table that contain the element `channel` measures."
function minerals_for(channel::AbstractString)
    names = collect(KJ._KJ["stoichiometry"].names)
    return filter(m -> !isnothing(stoichiometric_concentration(m, channel)), names)
end

"""
Group label for analysis `sname` tagged with reference material `rm`.

Mirrors KJ's two ways of adding standards: by prefix the group is named for the
shared prefix (`"BP - 01"` → `"BP - "`), by number it is named for the
reference material. Naming groups for the prefix lets two groups share one
reference material, which the Re-Os workflow needs.
"""
group_label(sname::AbstractString, rm::AbstractString, scope::Symbol) =
    scope === :prefix ? name_prefix(sname) : String(rm)

"""
Analysis name without its trailing run number, which may be in brackets:
`"BP - 01"` → `"BP - "`, `"MDC (2)"` → `"MDC ("`. A name without one is its own
prefix.
"""
function name_prefix(sname::AbstractString)
    m = match(r"^(.*?)\d+[\)\]]?\s*$", sname)
    return isnothing(m) || isempty(m[1]) ? String(sname) : String(m[1])
end

"Indices of the analyses whose name starts with `prefix`."
analyses_with_prefix(run::AbstractVector{KJ.Sample}, prefix::AbstractString) =
    findall(samp -> startswith(samp.sname, prefix), run)

"""
    tag!(s, row, rm; scope = :prefix)

Make analysis `row` a reference-material analysis of `rm`. With `scope = :prefix`
every analysis sharing its name prefix joins the group (KJ's "select samples by
prefix"); with `:single` only that analysis does ("by number").
"""
function tag!(s::Session, row::Integer, rm::AbstractString; scope::Symbol = :prefix)
    run = s.run[]
    sname = run[row].sname
    label = group_label(sname, rm, scope)
    rows = scope === :prefix ? analyses_with_prefix(run, label) : [row]
    for i in rows
        run[i].group = label
    end
    relabelled!(s; set = label => String(rm))
    return label
end

"""
    untag!(s, row; scope = :group)

Return analyses to the `"sample"` group: every analysis in `row`'s group
(`scope = :group`), or only `row` (`:single`).
"""
function untag!(s::Session, row::Integer; scope::Symbol = :group)
    run = s.run[]
    group = run[row].group
    rows = scope === :group ? findall(samp -> samp.group == group, run) : [row]
    for i in rows
        run[i].group = SAMPLE_GROUP
    end
    relabelled!(s)
    return
end

"""
Sync the configuration with the group labels on the analyses after they were
edited: groups no analysis carries any more are dropped, `set` adds or updates
one group's reference material. Then notify `run` so the table redraws.
"""
function relabelled!(s::Session; set::Union{Nothing, Pair{String, String}} = nothing)
    present = Set(samp.group for samp in s.run[])
    groups = filter(((g, _),) -> g in present, s.config[].groups)
    isnothing(set) || (groups[set.first] = set.second)
    roles = filter(((g, _),) -> haskey(groups, g), s.config[].roles)
    s.config[] = with(s.config[]; groups = groups, roles = roles)
    notify(s.run)
    return
end

"Assign reference material `rm` to `group`."
set_reference!(s::Session, group::AbstractString, rm::AbstractString) =
    configure!(s; groups = merge(s.config[].groups, Dict(String(group) => String(rm))))

"Use `group` as a fractionation standard, mass-bias standard, or neither."
function set_role!(s::Session, group::AbstractString, role::Symbol)
    role in GROUP_ROLES || throw(ArgumentError("role must be one of $GROUP_ROLES, got $role"))
    return configure!(s; roles = merge(s.config[].roles, Dict(String(group) => role)))
end

"Groups of reference-material analyses in the run, sorted."
groups(s::Session) = sort!(collect(keys(s.config[].groups)))

"Polynomial orders and pulse/analog cutoff, KJ's `options` menu."
set_options!(s::Session; nblank = s.config[].nblank, ndrift = s.config[].ndrift,
             ndown = s.config[].ndown, PAcutoff = s.config[].PAcutoff) =
    configure!(s; nblank, ndrift, ndown, PAcutoff)

"Why `KJ.process!` cannot run on the current state, or `nothing` if it can."
function process_problem(s::Session)
    isempty(s.run[]) && return "Load a data folder first."
    method = s.method[]
    isnothing(method) && return "Choose the method's channels first (Method…)."
    return process_problem(method)
end

process_problem(m::KJ.Gmethod) = isempty(m.standards) ?
    "Tag at least one fractionation standard: click an analysis' group cell, " *
    "and check its role under References…" : nothing

process_problem(m::KJ.Cmethod) = isempty(m.groups) ?
    "Tag at least one reference glass: click an analysis' group cell." :
    isnothing(m.internal[1]) ? "Choose the internal standard (Method…)." : nothing

"""
    process!(s) -> Union{Nothing, Task}

Fit the run, KJ's `process` step. The fit runs on a worker thread so the window
stays responsive (start Julia with `--threads=auto`); `busy` is true meanwhile
and the dashboard covers itself, because `KJ.process!` writes the outlier flags
of the analyses the plots are drawing.

Groups are not reassigned (`setGroup = false`, as in the TUI), so the analyses
the user tagged one by one stay as tagged. A result computed for a method that
has since changed is discarded.
"""
function process!(s::Session)
    problem = process_problem(s)
    isnothing(problem) || return report!(s, :warn, problem)
    s.busy[] && return report!(s, :warn, "A fit is already running.")
    run, method = s.run[], s.method[]
    s.busy[] = true
    report!(s, :info, "Fitting…")
    # The continuation runs on this (the render) thread, so the observables
    # below are never written concurrently with drawing.
    return @async begin
        fit = try
            fetch(Threads.@spawn KJ.process!(run, method; setGroup = false))
        catch err
            # The TaskFailedException carries KJ's own backtrace.
            @error "KJ.process! failed" exception = err
            cause = err isa TaskFailedException ? err.task.exception : err
            s.status[] = Status(:error, "Processing failed: " * sprint(showerror, cause))
            nothing
        finally
            s.busy[] = false
        end
        if isnothing(fit)
        elseif s.method[] === method
            s.fit[] = fit
            notify(s.sample)   # outlier flags changed
            warning = fit_warning(fit)
            isnothing(warning) ? report!(s, :info, "Fit done.") : report!(s, :warn, warning)
        else
            report!(s, :warn, "The method changed while fitting; the result was discarded.")
        end
    end
end

"""
A fit KJ returned without a usable covariance (all zeros) has not converged to
anything meaningful, typically because of a wrong standard or correction.
"""
fit_warning(fit::KJ.Gfit) = all(iszero, fit.covmat) ?
    "The fit is degenerate (zero covariance): check the standards, their roles and the " *
    "interference corrections." : nothing
fit_warning(::KJ.Cfit) = nothing

"""
What an export writes: `AnalysisResults()` is KJ's `export` menu, averaged
ratios or concentrations; `InternalIsochrons()` is the export of the TUI's
"Internal isochrons" menu, one internal isochron age per analysis.
"""
abstract type ExportTable end
struct AnalysisResults <: ExportTable end
struct InternalIsochrons <: ExportTable end

"""
Table to export: averaged isotope ratios per analysis for geochronology
(`KJ.averat`), mean concentrations for concentration mode, or the age and
initial ratio of each analysis's internal isochron (`KJ.internochron`).
"""
results(run, m::KJ.Gmethod, fit::KJ.Gfit, ::AnalysisResults) = KJ.averat(run, m, fit)
results(run, m::KJ.Cmethod, fit::KJ.Cfit, ::AnalysisResults) = KJ.concentrations(run, m, fit)
results(run, m::KJ.Gmethod, fit::KJ.Gfit, ::InternalIsochrons) = KJ.internochron(run, m, fit)

"Why the table cannot be exported, or `nothing` if it can."
function export_problem(s::Session, ::AnalysisResults = AnalysisResults())
    isnothing(s.fit[]) && return "Process the data before exporting."
    s.method[] isa KJ.Cmethod && isnan(s.config[].internal_concentration) &&
        return "Set the internal standard's concentration (Method…) to compute concentrations."
    return nothing
end

function export_problem(s::Session, ::InternalIsochrons)
    s.method[] isa KJ.Cmethod && return "Internal isochrons need a geochronology method."
    isnothing(s.fit[]) && return "Process the data before exporting."
    return nothing
end

"File types the save dialog offers: IsoplotR's `.json` only for geochronology results."
save_filter(m::KJ.Gmethod, ::AnalysisResults) = "csv,json"
save_filter(m, ::ExportTable) = "csv"

"Whether `path` asks for an IsoplotR file rather than a `.csv` table."
isoplotr_json(path, m::KJ.Gmethod, ::AnalysisResults) = lowercase(splitext(path)[2]) == ".json"
isoplotr_json(path, m, ::ExportTable) = false

"""
    export_results(s, path, table = AnalysisResults())

Write `table` to `path`: for the analysis results a `.json` path writes an
IsoplotR file (geochronology only), anything else a `.csv` table, as KJ's
`export` menu does. The internal isochrons are always a `.csv` table.
"""
function export_results(s::Session, path::AbstractString, what::ExportTable = AnalysisResults())
    problem = export_problem(s, what)
    isnothing(problem) || return report!(s, :warn, problem)
    table = results(s.run[], s.method[], s.fit[], what)
    if isoplotr_json(path, s.method[], what)
        KJ.export2IsoplotR(table, s.method[]; fname = path)
    else
        path = splitext(path)[2] == "" ? path * ".csv" : path
        CSV.write(path, table)
    end
    report!(s, :info, "Exported $(size(table, 1)) analyses to $path")
    return path
end

# In-place edits of the analysis on screen. KJ's setters keep the windows as
# row-index pairs; `notify(s.sample)` redraws every plot that reads them.

set_blank_windows!(s::Session, wins) = (KJ.setBwin!(s.sample[], wins); notify(s.sample); s)
set_signal_windows!(s::Session, wins) = (KJ.setSwin!(s.sample[], wins); notify(s.sample); s)

"Flip the outlier flag of row `row` of the analysis on screen."
function toggle_outlier!(s::Session, row::Integer)
    flags = s.sample[].dat.outlier
    flags[row] = !flags[row]
    notify(s.sample)
    return s
end

# Interference corrections, KJ's `interferences` menu. They live in the
# configuration per role and are applied to the method's pairings by
# `build_method`.

interference_specs(s::Session, role::Symbol) =
    get(s.config[].interferences, role, AbstractInterferenceSpec[])

function set_interference_specs!(s::Session, role::Symbol, specs)
    all_specs = copy(s.config[].interferences)
    isempty(specs) ? delete!(all_specs, role) :
        (all_specs[role] = Vector{AbstractInterferenceSpec}(specs))
    return configure!(s; interferences = all_specs)
end

"Isotope a role measures, i.e. the mass interferences are looked up at."
role_target(s::Session, role::Symbol) =
    is_concentration(s.config[]) || isempty(s.config[].channels[role]) ? "" : proxy(s.config[], role)

"Channel a role is measured on, e.g. `\"Hf176 -> 258\"` for Lu-Hf's D."
role_channel(s::Session, role::Symbol) = s.config[].channels[role]

"""
Add the poly-isotopic correction of `ion` on `role`, measuring its proxy on the
channel [`default_proxy_channel`](@ref) picks. Adding an ion twice is a no-op.
"""
function add_interference!(s::Session, role::Symbol, ion::AbstractString)
    specs = interference_specs(s, role)
    any(spec -> spec isa InterferenceSpec && spec.ion == ion, specs) && return s
    channel = default_proxy_channel(ion, role_channel(s, role), channels(s))
    return set_interference_specs!(s, role, [specs; InterferenceSpec(ion; channel)])
end

"Add an empty mono-isotopic correction to fill in, unless one is already waiting."
function add_mono_interference!(s::Session, role::Symbol)
    specs = interference_specs(s, role)
    any(spec -> spec isa MonoInterferenceSpec && isempty(spec.channel), specs) && return s
    return set_interference_specs!(s, role, [specs; MonoInterferenceSpec()])
end

remove_interference!(s::Session, role::Symbol, i::Integer) =
    set_interference_specs!(s, role, deleteat!(copy(interference_specs(s, role)), i))

function replace_interference!(s::Session, role::Symbol, i::Integer,
                               spec::AbstractInterferenceSpec)
    specs = copy(interference_specs(s, role))
    specs[i] = spec
    return set_interference_specs!(s, role, specs)
end
