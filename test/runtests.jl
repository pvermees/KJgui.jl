using KJ, KJgui, GLMakie, Test, CSV, DataFrames, Statistics
using KJgui: Session, MethodConfig, CONCENTRATION, SAMPLE_GROUP

GLMakie.activate!(visible = false)

# Click-through walkthroughs of the whole dashboard (test/gui/walkthrough.jl).
include(joinpath("gui", "walkthrough.jl"))

const LUHF = joinpath(@__DIR__, "Lu-Hf")
const ICAP = joinpath(pkgdir(KJ), "test", "data", "iCap")

"A session with the Lu-Hf test data loaded."
function luhf_session()
    s = Session()
    KJgui.load!(s, LUHF)
    return s
end

row(s, name) = findfirst(samp -> samp.sname == name, s.run[])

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

"Wait for a background fit and return the fit."
function fit!(s)
    task = KJgui.process!(s)
    isnothing(task) || wait(task)
    return s.fit[]
end

"""
The Lu-Hf configuration of KJ's own tests: BP as fractionation standard,
NIST612 for mass bias, and the Lu176 interference on Hf176 measured through
the mass-shifted Lu175 channel.
"""
function luhf_reference!(s)
    KJgui.tag!(s, row(s, "BP - 01"), "BP")
    KJgui.tag!(s, row(s, "NIST612p - 01"), "NIST612")
    KJgui.set_role!(s, "NIST612p - ", :massbias)
    KJgui.add_interference!(s, :D, "Lu176")
    return s
end

"Median single-spot isochron age (Ma) of the analyses named `prefix…`."
function median_age(s, prefix)
    m, fit = s.method[], s.fit[]
    ages = map(filter(samp -> startswith(samp.sname, prefix), s.run[])) do samp
        x0, sx0, y0, sy0, rho = KJ.internochron(samp, m, fit)
        E = [sx0^2 rho * sx0 * sy0; rho * sx0 * sy0 sy0^2]
        KJ.x0y02t(x0, y0, E, m.name).t
    end
    return median(ages)
end

@testset "KJgui" begin

@testset "model: loading" begin
    s = luhf_session()
    @test length(s.run[]) == 81
    @test s.current[] == 1
    @test s.sample[].sname == "BP - 01"
    @test s.status[].level === :info
    # The channels KJ's own Lu-Hf tests use: P and d through proxy isotopes.
    cfg = s.config[]
    @test cfg.channels == (P = "Lu175 -> 175", D = "Hf176 -> 258", d = "Hf178 -> 260")
    m = s.method[]
    @test m isa KJ.Gmethod
    @test (m.P.ion, m.P.proxy) == ("Lu176", "Lu175")
    @test (m.d.ion, m.d.proxy) == ("Hf177", "Hf178")
    @test all(samp -> samp.group == SAMPLE_GROUP, s.run[])

    # A failed load says why and keeps what was loaded.
    KJgui.load!(s, joinpath(@__DIR__, "no such folder"))
    @test s.status[].level === :error
    @test length(s.run[]) == 81
    KJgui.load!(s, LUHF; format = "FIN2")
    @test s.status[].level in (:error, :warn)
    @test length(s.run[]) == 81
    # KJ only reads the folder itself: with the instrument files one level
    # down, the status names the subfolder to load instead.
    mktempdir() do parent
        write(joinpath(parent, "KJ_output.csv"), "sample,ratio\nBP,1.0\n")
        data = mkpath(joinpath(parent, "run.b"))
        cp(joinpath(LUHF, first(readdir(LUHF))), joinpath(data, "a.csv"))
        KJgui.load!(s, parent)
        @test s.status[].level === :error
        @test occursin("Its subfolder run.b holds .csv files", s.status[].message)
        @test length(s.run[]) == 81
    end

    # FIN2 has its own extension; .csv keeps the chosen format.
    @test KJgui.infer_format(LUHF, "ThermoFisher") == "ThermoFisher"
    KJgui.load!(s, ICAP; format = "ThermoFisher")
    @test s.run[][1].sname == "610-1"
    @test s.format[] == "ThermoFisher"

    KJgui.clear!(s)
    @test isempty(s.run[])
    @test isnothing(s.method[]) && isnothing(s.sample[])
end

@testset "model: method configuration" begin
    s = luhf_session()
    chans = KJgui.channels(s)
    # Every decay system gets three distinct channels.
    for name in KJgui.method_names()
        KJgui.set_method!(s, name)
        m = s.method[]
        @test m.name == name
        @test length(unique((m.P.channel, m.D.channel, m.d.channel))) == 3
    end
    KJgui.set_method!(s, "Lu-Hf")

    # Proxy overrides replace the isotope derived from the channel name.
    cfg = s.config[]
    KJgui.set_channels!(s, cfg.channels, KJgui.set_role(KJgui.NO_CHANNELS, :d, "Hf179"))
    @test s.method[].d.proxy == "Hf179"
    KJgui.set_channels!(s, cfg.channels)
    @test s.method[].d.proxy == "Hf178"

    # Reference glasses are offered in every decay system (mass bias,
    # interferences); concentrations offer only glasses.
    @test "QMolyHill" in KJgui.reference_materials("Re-Os")
    @test "NIST610" in KJgui.reference_materials("Re-Os")
    @test KJgui.reference_materials(CONCENTRATION) == collect(KJ._KJ["glass"].names)
    @test KJgui.default_role("NIST612") === :none
    @test KJgui.default_role("Hogsbo") === :standard

    KJgui.set_options!(s; nblank = 1, ndrift = 3, ndown = 0, PAcutoff = 1e7)
    m = s.method[]
    @test (m.nblank, m.ndrift, m.ndown, m.PAcutoff) == (1, 3, 0, 1e7)

    # Any method change drops the fit, which belongs to the old method, and
    # does so first: plots listen to the method at high priority and must
    # never see the new method paired with the old fit.
    fit_seen = Ref{Any}(:unset)
    on(_ -> (fit_seen[] = s.fit[]), s.method; priority = 100)
    s.fit[] = KJ.Gfit(s.method[])
    KJgui.set_options!(s; ndrift = 2)
    @test isnothing(s.fit[])
    @test isnothing(fit_seen[])
    @test occursin("Process again", s.status[].message)
end

@testset "model: Update reads new analyses, keeps the loaded ones" begin
    s = luhf_session()
    KJgui.tag!(s, row(s, "BP - 01"), "BP")
    first_bp = s.run[][1]
    KJgui.set_signal_windows!(s, [(150, 200)])
    # As if the last three analyses were acquired after loading.
    s.run[] = s.run[][1:(end - 3)]
    @test count(x -> x.group == "BP - ", s.run[]) == 26
    KJgui.update!(s)
    @test length(s.run[]) == 81
    @test s.status[].message == "Added 3 new analyses."
    @test s.run[][1] === first_bp
    @test s.run[][1].swin == [(150, 200)]
    @test s.run[][row(s, "BP - 27")].group == "BP - "      # joins its prefix group
    @test s.run[][row(s, "hogsbo_pul - 27")].group == KJgui.SAMPLE_GROUP
    KJgui.update!(s)
    @test s.status[].message == "No new analyses in Lu-Hf."
end

@testset "model: tagging reference materials" begin
    s = luhf_session()
    run = s.run[]
    # By prefix (KJ's addStandardsByPrefix): the group is named for the prefix.
    label = KJgui.tag!(s, row(s, "BP - 03"), "BP")
    @test label == "BP - "
    @test count(samp -> samp.group == "BP - ", run) == 27
    @test s.config[].groups == Dict("BP - " => "BP")
    @test s.method[].standards == Set(["BP - "])
    # Run numbers in brackets, as other instruments name their analyses.
    @test KJgui.name_prefix("MDC (2)") == "MDC ("
    @test KJgui.name_prefix("NIST610 (13)") == "NIST610 ("
    @test KJgui.name_prefix("GJ1 #01") == "GJ1 #"
    @test KJgui.name_prefix("Sample (A)") == "Sample (A)"
    @test KJgui.name_prefix("12345") == "12345"

    # By number: only that analysis, grouped under the material's name.
    KJgui.tag!(s, row(s, "hogsbo_pul - 02"), "Hogsbo"; scope = :single)
    @test count(samp -> samp.group == "Hogsbo", run) == 1
    @test s.config[].groups["Hogsbo"] == "Hogsbo"

    # Untagging the whole group drops it from the method.
    KJgui.untag!(s, row(s, "BP - 05"))
    @test all(samp -> samp.group != "BP - ", run)
    @test !haskey(s.config[].groups, "BP - ")
    KJgui.untag!(s, row(s, "hogsbo_pul - 02"); scope = :single)
    @test isempty(s.config[].groups)

    # Two groups can share one reference material (Re-Os needs this).
    KJgui.tag!(s, row(s, "BP - 01"), "NIST610")
    KJgui.tag!(s, row(s, "hogsbo_pul - 01"), "NIST610")
    @test s.config[].groups == Dict("BP - " => "NIST610", "hogsbo_pul - " => "NIST610")
    # Glass-backed groups stay out of the fits until given a role.
    @test isempty(s.method[].standards)
    KJgui.set_role!(s, "BP - ", :standard)
    KJgui.set_role!(s, "hogsbo_pul - ", :massbias)
    @test s.method[].standards == Set(["BP - "])
    @test s.method[].bias.standards == Set(["hogsbo_pul - "])
    @test_throws ArgumentError KJgui.set_role!(s, "BP - ", :bogus)

    # Switching decay system drops assignments the new method does not know.
    KJgui.set_reference!(s, "BP - ", "BP")
    KJgui.set_method!(s, "U-Pb")
    @test !haskey(s.config[].groups, "BP - ")
    @test haskey(s.config[].groups, "hogsbo_pul - ")   # NIST610 is a glass
end

@testset "model: processing Lu-Hf like KJ's own tests" begin
    s = luhf_reference!(luhf_session())
    m = s.method[]
    @test m.groups == Dict("BP - " => "BP", "NIST612p - " => "NIST612")
    @test m.standards == Set(["BP - "])
    @test m.bias.standards == Set(["NIST612p - "])
    @test m.D.interferences["Lu176"].channel == "Lu175 -> 257"
    @test isnothing(KJgui.process_problem(s))

    # Broken (here and below) until KJ's outlier detection handles signal
    # windows shorter than 5 rows: NIST612p - 26 has one, so KJ.process! fails.
    fit = fit!(s)
    @test_broken fit isa KJ.Gfit
    @test_broken s.status[].message == "Fit done."
    @test !s.busy[]
    # Hogsbo garnet is 1029.7 ± 0.7 Ma (Romer and Smeds 1996).
    @test_broken 990 < median_age(s, "hogsbo_pul") < 1070
    @test_broken isnothing(KJgui.fit_warning(fit))
    # Tagged one by one stays tagged one by one: no setGroup! on process.
    @test count(samp -> samp.group == "BP - ", s.run[]) == 27

    # Export: averaged ratios as csv, or an IsoplotR json.
    dir = mktempdir()
    csv = KJgui.export_results(s, joinpath(dir, "results"))
    @test_broken endswith(csv, ".csv")
    @test_broken size(CSV.read(csv, DataFrame), 1) == 81
    @test_broken "Lu176/Hf176" in names(CSV.read(csv, DataFrame))
    json = KJgui.export_results(s, joinpath(dir, "results.json"))
    @test_broken isfile(json) && occursin("Lu-Hf", read(json, String))
    # The TUI's internal isochron export: one age per analysis, always a csv.
    iso = KJgui.export_results(s, joinpath(dir, "internochrons"), KJgui.InternalIsochrons())
    @test_broken size(CSV.read(iso, DataFrame), 1) == 81
    @test_broken names(CSV.read(iso, DataFrame)) == ["name", "t", "s[t]", "y₀", "s[y₀]", "ρ"]
end

@testset "model: a wrong interference pairing gives a degenerate fit" begin
    # The pairing the interference dialog flags (on-mass Lu175 for a target
    # measured with an 82 amu shift) over-subtracts Hf176, and KJ's fit
    # degenerates; the status bar says so instead of showing a bogus age.
    s = luhf_reference!(luhf_session())
    KJgui.replace_interference!(s, :D, 1, KJgui.InterferenceSpec("Lu176"; channel = "Lu175 -> 175"))
    fit!(s)
    @test_broken s.status[].level === :warn
    @test_broken occursin("degenerate", s.status[].message)
end

@testset "model: processing guards" begin
    s = luhf_session()
    @test occursin("fractionation standard", KJgui.process_problem(s))
    @test isnothing(KJgui.process!(s))
    @test s.status[].level === :warn
    @test isnothing(s.fit[])
    @test occursin("Process", KJgui.export_problem(s))

    # A result for a method that changed while fitting is discarded.
    luhf_reference!(s)
    task = KJgui.process!(s)
    @test s.busy[]
    @test isnothing(KJgui.process!(s))            # no second fit meanwhile
    KJgui.set_options!(s; ndrift = 1)
    wait(task)
    @test isnothing(s.fit[])
    @test_broken occursin("discarded", s.status[].message)
end

@testset "model: concentrations like KJ's own tests" begin
    s = luhf_session()
    KJgui.set_method!(s, CONCENTRATION)
    @test s.method[] isa KJ.Cmethod
    @test occursin("glass", KJgui.process_problem(s))
    # Groups are named for the prefix here too; KJ maps them via `groups`.
    KJgui.tag!(s, row(s, "NIST612p - 01"), "NIST612")
    @test s.method[].groups == Dict("NIST612p - " => "NIST612")
    @test occursin("internal standard", KJgui.process_problem(s))
    KJgui.set_internal_standard!(s, "Al27 -> 27", 11167)
    @test s.method[].internal == ("Al27 -> 27", 11167.0)

    @test_broken fit!(s) isa KJ.Cfit
    dir = mktempdir()
    conc = KJgui.export_results(s, joinpath(dir, "conc.csv"))
    @test_broken size(CSV.read(conc, DataFrame), 1) == 81
    @test_broken any(startswith("ppm[Al]"), names(CSV.read(conc, DataFrame)))

    # Without the internal standard's concentration there is nothing to export.
    KJgui.set_internal_standard!(s, "Al27 -> 27", NaN)
    fit!(s)
    @test_broken occursin("concentration", KJgui.export_problem(s))
    @test occursin("geochronology", KJgui.export_problem(s, KJgui.InternalIsochrons()))

    # Stoichiometry, KJ's `mineral` step: wt% → ppm.
    @test KJgui.stoichiometric_concentration("apatite", "Ca43 -> 43") ≈ 39.36e4
    @test KJgui.stoichiometric_concentration("zircon", "Ca43 -> 43") === nothing
    @test KJgui.minerals_for("Zr90 -> 90") == ["zircon"]
end

@testset "model: interference science" begin
    s = luhf_session()
    chans = KJgui.channels(s)
    # The target is measured mass-shifted, so is its proxy (KJ's own pairing).
    @test KJgui.default_proxy_channel("Lu176", "Hf176 -> 258", chans) == "Lu175 -> 257"
    spec = KJgui.InterferenceSpec("Lu176"; channel = "Lu175 -> 257")
    @test spec.proxy == "Lu175"
    built = KJgui.interference(spec)
    @test (built.proxy, built.channel) == ("Lu175", "Lu175 -> 257")
    @test KJgui.InterferenceSpec("Re187"; channel = "Re185 -> 249").proxy == "Re185"
    mono = KJgui.MonoInterferenceSpec(channel = "Tm169 -> 185", metal = "Lu175 -> 191",
                                      oxide = "Ir191 -> 191", standards = ["Nist_REEint"])
    @test KJgui.interference_key(mono) == "Tm169 -> 185"
    @test KJgui.interference(mono).standards == Set(["Nist_REEint"])
    # KJ's `setInterferenceProxy` fallback.
    @test isempty(KJgui.InterferenceSpec("Lu176"; channel = "channel 7").proxy)
    @test KJgui.proxy_candidates("Lu176") == ["Lu175", "Lu176"]

    # The cross-check against IsoplotR's constants flags KJ's Lu row.
    @test length(KJgui.REFERENCE_IRATIOS) >= 40
    @test KJgui.REFERENCE_IRATIOS["Lu176Lu175"] == 0.02668
    @test !haskey(KJgui.REFERENCE_IRATIOS, "U238")
    # KJ's and IsoplotR's tables agree to 0.5%, which is not flagged; a
    # tighter tolerance shows the check would catch a real discrepancy.
    @test KJgui.ratio_check("Lu176", "Lu175")[1] === :ok
    @test KJgui.ratio_check("Lu176", "Lu175"; rtol = 1e-3)[1] === :mismatch
    @test KJgui.ratio_check("Re187", "Re185")[1] === :ok
    @test occursin("✓", first(KJgui.ratio_label(spec)))
    @test occursin("mass shift", KJgui.interference_problem(
        KJgui.InterferenceSpec("Lu176"; channel = "Lu175 -> 175"), "Hf176 -> 258", chans))

    # Session operations: half-configured or stale rows stay out of the method.
    KJgui.add_mono_interference!(s, :P)
    KJgui.add_mono_interference!(s, :P)                 # no second blank row
    @test length(KJgui.interference_specs(s, :P)) == 1
    @test isempty(s.method[].P.interferences)
    KJgui.remove_interference!(s, :P, 1)
    @test isempty(KJgui.interference_specs(s, :P))
    KJgui.add_interference!(s, :D, "Lu176")
    KJgui.add_interference!(s, :D, "Lu176")
    @test length(KJgui.interference_specs(s, :D)) == 1
    KJgui.replace_interference!(s, :D, 1, KJgui.InterferenceSpec("Lu176"; channel = "Lu175 -> 175"))
    @test s.method[].D.interferences["Lu176"].channel == "Lu175 -> 175"
    @test !KJgui.is_applicable(spec, ["Aa1 -> 1"])
end

@testset "model: windows and outliers" begin
    s = luhf_session()
    samp = s.sample[]
    KJgui.set_signal_windows!(s, [(70, 100), (110, 130)])
    @test samp.swin == [(70, 100), (110, 130)]
    KJgui.toggle_outlier!(s, 42)
    @test samp.dat.outlier[42]
    KJgui.toggle_outlier!(s, 42)
    @test !any(samp.dat.outlier)
    KJgui.step!(s, -1)
    @test s.current[] == 81          # wraps around
    KJgui.select!(s, 500)
    @test s.current[] == 81          # out of range is ignored
end

@testset "recipes" begin
    run = KJ.load(LUHF; format = "Agilent")
    samp = run[1]
    chans = KJ.getChannels(samp)

    f = Figure()
    ax = Axis(f[1, 1])
    p = KJgui.sampleplot!(ax, samp)
    Makie.update_state_before_display!(f)
    @test length(Makie.get_plots(p)) == length(chans)
    @test length(Legend(f[1, 2], ax).entrygroups[][1][2]) == length(chans)
    p.channels = chans[1:3]
    p.highlight = [chans[2]]
    Makie.update_state_before_display!(f)
    @test [l.label[] for l in Makie.get_plots(p)] == chans[1:3]
    @test [l.linewidth[] for l in Makie.get_plots(p)] ≈ [1.2, 3.0, 1.2]

    f = Figure()
    ax = Axis(f[1, 1])
    r = KJgui.ratioplot!(ax, samp; numerators = [chans[1], chans[end]], denominator = chans[end])
    Makie.update_state_before_display!(f)
    # A numerator equal to the denominator carries no information and is skipped.
    @test [l.label[] for l in Makie.get_plots(r)] == ["$(chans[1])/$(chans[end])"]

    # Heatbars: one bar per channel the analysis has, its count rate above
    # the blank as opacity, scaled to 1 at its maximum.
    f = Figure()
    hb = KJgui.heatbars!(Axis(f[1, 1]), samp; channels = ["Lu175 -> 175", "no such", "Hf176 -> 258"])
    Makie.update_state_before_display!(f)
    @test hb.bar_names[] == ["Lu175 -> 175", "Hf176 -> 258"]
    @test size(hb.bar_colors[]) == (nrow(samp.dat), 2)
    alphas = [c.alpha for c in hb.bar_colors[]]
    @test all(a -> 0 <= a <= 1, alphas)
    @test all(==(1), maximum(alphas; dims = 1))
    blank, _, _ = KJ.windows2selection(samp.bwin)
    @test median(alphas[blank, 1]) < 0.01

    f = Figure()
    ax = Axis(f[1, 1])
    sel, _, _ = KJ.windows2selection(samp.swin)
    samp.dat.outlier[sel[5]] = true
    b = KJgui.biplot!(ax, samp; x_numerator = "Lu175 -> 175", y_numerator = "Hf178 -> 260",
                      denominator = "Hf176 -> 258")
    Makie.update_state_before_display!(f)
    # One point per signal-window row; blank rows are background, not sample.
    @test b.rows[] == sel
    @test length(b.points[]) == length(sel)
    @test length(b.outliers[]) == 1
    @test isempty(b.age_label[])

    # With a fit: corrected ratios of the fitted rows, the isochron and its age.
    s = luhf_reference!(luhf_session())
    fit!(s)
    samp = s.run[][row(s, "hogsbo_pul - 05")]
    f = Figure()
    ax = Axis(f[1, 1])
    b = KJgui.biplot!(ax, samp; x_numerator = "Lu175 -> 175", y_numerator = "Hf178 -> 260",
                      denominator = "Hf176 -> 258", method = s.method[], fit = s.fit[])
    Makie.update_state_before_display!(f)
    sel, _, _ = KJ.windows2selection(samp.swin)
    @test b.rows[] == filter(r -> !samp.dat.outlier[r], sel)
    @test_broken occursin(r"t = .* ± .* Ma", b.age_label[])
    @test_broken length(b.line[]) == 2
    @test all(b.band_lo[] .<= b.band_hi[])
    @test KJgui.age_label(1029.7, 0.7) == "t = 1029.7 ± 0.7 Ma"
    @test KJgui.age_label(1029.7, 0.0) == "t = 1030.0 Ma (no uncertainty)"
    @test KJgui.age_label(NaN, 1.0) == "no age"
    # Autolimits follow the points; the isochron's own box starts at the origin.
    @test Makie.data_limits(b).origin[1] > 0
    @test_broken b.isochron[].limits.origin == [0, 0]
    # `KJ.internoplot`'s box: 5% beyond the farthest point or 1σ intercept.
    pts = [Point2f(1, 2), Point2f(3, 1), Point2f(NaN, 9)]
    @test KJgui.internoplot_limits(pts, 10.0, 1.0, 5.0, 0.5) ≈ Rect2d(0, 0, 11.55, 5.775)
    @test KJgui.internoplot_limits([Point2f(20, 8)], 10.0, 1.0, 5.0, 0.5) ≈ Rect2d(0, 0, 21, 8.4)
    @test isnothing(KJgui.internoplot_limits(pts, NaN, 1.0, 5.0, 0.5))

    # Fit predictions are drawn for reference materials only.
    bp = s.run[][row(s, "BP - 01")]
    curves = KJgui.fit_curves(bp, KJgui.ChannelColumn.(chans), s.method[], s.fit[])
    @test_broken any(!isempty, curves)
end

@testset "dashboard" begin
    s = luhf_session()
    d = KJgui.Dashboard(s)
    fig = d.fig
    Makie.update_state_before_display!(fig)

    # Table and session follow each other.
    d.table.i_selected = 12
    d.table.selection = (; idx = 12, name = s.run[][12].sname)
    @test s.current[] == 12
    KJgui.step!(s, 1)
    @test d.table.i_selected[] == 13
    KJgui.select!(s, 70)
    @test d.table.scroll_offset[] > 0               # scrolled into view
    @test occursin(s.run[][70].sname, d.signals.title.text[])

    # Count rates show the method's channels, with a legend.
    @test d.signals.shown[] == collect(s.config[].channels)
    @test !isnothing(d.signals.legend[])

    # Group cell → picker → tag by prefix.
    d.table.on_cell_click[](d.table, row(s, "BP - 02"), KJgui.GROUP_COLUMN, "sample")
    @test isopen(d.group_picker)
    button(d.group_picker, "BP").clicks[] += 1
    @test !isopen(d.group_picker)
    @test count(samp -> samp.group == "BP - ", s.run[]) == 27
    @test occursin("BP - ", only(unique(d.table.data[][:group][1:3:end])))

    # References: one row per group with the material preselected.
    open!(d.references)
    menus = blocks(Makie.Menu, d.references)
    @test [m.selection[] for m in menus] == ["BP", "fractionation"]
    menus[2].i_selected = 2                          # mass bias
    @test s.method[].bias.standards == Set(["BP - "])
    close!(d.references)

    # Method dialog edits a draft; only Apply commits it.
    open!(d.method_dialog)
    KJgui.choose_method!(d.method_dialog, "Rb-Sr")
    @test s.config[].name == "Lu-Hf"
    close!(d.method_dialog)
    @test s.config[].name == "Lu-Hf"
    open!(d.method_dialog)
    KJgui.choose_method!(d.method_dialog, CONCENTRATION)
    KJgui.apply!(d.method_dialog)
    @test s.method[] isa KJ.Cmethod
    # Concentration mode has no ratio plots or isochron.
    @test !d.biplot.ax.blockscene.visible[]
    @test !d.ratios.add_button.blockscene.visible[]
    @test d.signals.shown[] == KJgui.channels(s)
    open!(d.method_dialog)
    KJgui.choose_method!(d.method_dialog, "Lu-Hf")
    KJgui.apply!(d.method_dialog)
    @test s.method[] isa KJ.Gmethod
    @test d.biplot.ax.blockscene.visible[]

    # Ratio plots: one combined axis, or one axis per numerator.
    open!(d.add_ratio)
    @test d.add_ratio.numerators[] == ["Lu175 -> 175", "Hf178 -> 260"]
    @test d.add_ratio.denominator[] == "Hf176 -> 258"
    button(d.add_ratio, "Add").clicks[] += 1
    @test KJgui.naxes(d.ratios) == 1
    d.ratios.combined[] = false
    @test KJgui.naxes(d.ratios) == 2
    KJgui.remove_ratio!(d.ratios, 1)
    @test KJgui.naxes(d.ratios) == 0

    # Channels dialog toggles what the count-rate plot shows.
    KJgui.toggle!(d.signals.shown, "Al27 -> 27", true)
    @test "Al27 -> 27" in [l.label[] for l in Makie.get_plots(d.signals.plot)]

    # Heatbars: hidden until toggled, then a bar per channel of the count rates.
    @test !d.heatbars.ax.blockscene.visible[]
    d.heatbars.button.clicks[] += 1
    @test d.heatbars.ax.blockscene.visible[]
    @test d.heatbars.channels[] == d.signals.shown[]
    d.heatbars.button.clicks[] += 1
    @test !d.heatbars.ax.blockscene.visible[]

    # Interference dialog: only D has an interferable mass in this run.
    open!(d.interferences)
    @test haskey(d.interferences.menus, (:D, :add))
    @test !haskey(d.interferences.menus, (:P, :add))
    d.interferences.menus[(:D, :add)].selection = "Lu176"
    @test s.method[].D.interferences["Lu176"].channel == "Lu175 -> 257"
    d.interferences.menus[(:D, 1, :channel)].selection = "Lu175 -> 175"
    @test KJgui.interference_specs(s, :D)[1].channel == "Lu175 -> 175"
    d.interferences.buttons[(:D, 1)].clicks[] += 1
    @test isempty(s.method[].D.interferences)
    close!(d.interferences)

    # Options apply straight to the method.
    open!(d.options)
    options_menus = blocks(Makie.Menu, d.options)
    options_menus[2].i_selected = 1                  # drift order 1
    @test s.method[].ndrift == 1
    close!(d.options)

    # Processing covers the window, so nothing can change under the fit.
    mp = Point2f(100, 500)
    @test isnothing(Makie.find_topmost_cover(fig.scene, mp))
    s.busy[] = true
    @test Makie.find_topmost_cover(fig.scene, mp) === d.processing.overlay
    s.busy[] = false
    @test isnothing(Makie.find_topmost_cover(fig.scene, mp))

    # Exporting without a fit explains itself instead of opening a dialog.
    d.buttons[:export].clicks[] += 1
    @test occursin("Process", s.status[].message)
    s.status[] = KJgui.Status(:info, "")
    d.buttons[:internochrons].clicks[] += 1
    @test occursin("Process", s.status[].message)
end

@testset "dashboard: no data loaded" begin
    # How the desktop app starts: an empty run must lay out and draw.
    d = KJgui.Dashboard(Session())
    Makie.update_state_before_display!(d.fig)
    @test all(isfinite, d.signals.ax.finallimits[].origin)
    @test d.signals.title.text[] == "no data loaded"
    d.buttons[:process].clicks[] += 1
    @test occursin("Load a data folder", d.session.status[].message)
    # The plots were created without a sample: loading data into them, and
    # clearing it again, must redraw.
    KJgui.load!(d.session, LUHF)
    Makie.colorbuffer(d.fig)
    @test startswith(d.signals.title.text[], "1/81")
    KJgui.clear!(d.session)
    Makie.colorbuffer(d.fig)
    @test d.signals.title.text[] == "no data loaded"
end

@testset "dashboard: plot interactions" begin
    s = luhf_session()
    d = KJgui.Dashboard(s)
    ax = d.signals.ax
    Makie.update_state_before_display!(d.fig)
    samp = s.sample[]
    t = samp.dat[!, 1]
    event(type, x, y = 0.0) = Makie.MouseEvent(type, 0.0, Point2d(x, y), Point2f(0, 0), 0.0,
                                               Point2d(0, 0), Point2f(0, 0))
    drag = Makie.interactions(ax)[:window_drag][2]

    # Drag the signal window's right edge inwards.
    right = t[samp.swin[1][2]]
    @test drag(event(MouseEventTypes.leftdragstart, right), ax) == Consume(true)
    drag(event(MouseEventTypes.leftdrag, right - 10), ax)
    drag(event(MouseEventTypes.leftdragstop, right - 10), ax)
    @test t[samp.swin[1][2]] < right - 9
    # Away from any handle the drag is left to the axis.
    middle = (t[samp.bwin[1][1]] + t[samp.bwin[1][2]]) / 2 + 0.5
    @test drag(event(MouseEventTypes.leftdragstart, middle), ax) == Consume(false)

    # t0 moves the windows with it.
    t0, bwin_end = samp.t0, samp.bwin[1][2]
    drag(event(MouseEventTypes.leftdragstart, t0), ax)
    drag(event(MouseEventTypes.leftdrag, t0 + 3), ax)
    drag(event(MouseEventTypes.leftdragstop, t0 + 3), ax)
    @test samp.t0 > t0
    @test samp.bwin[1][2] > bwin_end

    # A new window grows from where it was started.
    nb = length(samp.bwin)
    edge = KJgui.add_window!(s, t[3])
    @test edge isa KJgui.BlankEdge && length(samp.bwin) == nb + 1
    KJgui.drag!(s, edge, t[8])
    @test samp.bwin[end] == (3, 8)

    # Double-click flags the nearest row as an outlier, on the time axis...
    toggle = Makie.interactions(ax)[:toggle_outlier][2]
    toggle(event(MouseEventTypes.leftdoubleclick, t[42]), ax)
    @test samp.dat.outlier[42]
    toggle(event(MouseEventTypes.leftclick, t[42]), ax)
    @test samp.dat.outlier[42]                       # single clicks do nothing
    toggle(event(MouseEventTypes.leftdoubleclick, t[42]), ax)
    @test !any(samp.dat.outlier)

    # ...and on the isochron, through the point's row.
    bax = d.biplot.ax
    pts = d.biplot.plot.points[]
    rows = d.biplot.plot.rows[]
    k = findfirst(i -> all(isfinite, pts[i]) && rows[i] > samp.swin[1][1], eachindex(pts))
    pick = Makie.interactions(bax)[:toggle_outlier][2]
    pick(event(MouseEventTypes.leftdoubleclick, pts[k][1], pts[k][2]), bax)
    @test samp.dat.outlier[d.biplot.plot.rows[][k]]
    # Far from every point, in a corner of the axis, a double-click flags nothing.
    lims = bax.finallimits[]
    flagged = count(samp.dat.outlier)
    pick(event(MouseEventTypes.leftdoubleclick, lims.origin[1], lims.origin[2] + lims.widths[2]), bax)
    @test count(samp.dat.outlier) == flagged
end

@testset "GUI walkthrough" begin
    KJguiWalkthrough.walkthrough_luhf(LUHF)
end

KJguiWalkthrough.edge_cases(LUHF)

end
