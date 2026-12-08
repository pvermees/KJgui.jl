# KJgui

A graphical user interface for [KJ](https://github.com/pvermees/KJ.jl), the free
and open LA-ICP-MS data reduction package written in
[Julia](https://julialang.org/). It covers the same workflow as KJ's text interface
(`KJ.TUI()`): load a run, pick a decay system or concentration mode, tag reference
materials, configure interferences and options, inspect and edit every analysis,
process, and export.

## Installation

KJgui needs [Julia](https://julialang.org/downloads/) 1.12 (with juliaup:
`juliaup add 1.12`) and a graphics driver with OpenGL 3.3 or newer (`Xvfb` when
running headless). It tracks development branches of Makie and KJ, so install it
one of these two ways rather than from the package registry.

### Try it out

Clone KJgui and run it in its app environment, whose `Project.toml` pins KJ and
Makie to the branches KJgui is developed against:

```sh
git clone https://github.com/pvermees/KJgui.jl
cd KJgui.jl
julia +1.12 --project=app -e 'using Pkg; Pkg.instantiate()'
julia +1.12 --project=app --threads=auto -m KJguiApp test/Lu-Hf
```

The `instantiate` step downloads and precompiles everything once, which takes
several minutes. The last line opens the dashboard on the example Lu-Hf data in
`test/`; give it your own data folder instead, or nothing to start empty and pick
one with **Load data folder…**. `-m KJguiApp --help` lists the options. To update
later, `git pull` and run the first `julia` line with `Pkg.update()` instead of
`Pkg.instantiate()`, which also fetches the newest commits of those branches.

### In your own Julia environment

To script with KJgui alongside other packages, add it and its development
dependencies at the Julia prompt:

```julia
using Pkg
pkg"add ComputePipeline#sd/breaking-gui Makie#sd/breaking-gui GLMakie#sd/breaking-gui https://github.com/pvermees/KJ.jl https://github.com/pvermees/KJgui.jl"
```

### Desktop app

Bundles with Julia and everything precompiled, which need no Julia installation,
will be published for Linux, macOS and Windows with the first KJgui release; see
[app/README.md](app/README.md). Until then, use one of the routes above.

## Usage

Start Julia with several threads, so the window stays responsive while KJ fits:

```sh
julia --threads=auto
```

```julia
using KJgui
run_gui()                          # pick a folder with "Load data folder…"
run_gui(path = "path/to/data")     # or open one directly
```

The buttons above the table load and label the data, the method's buttons
below them configure it, and Process and the exports sit under the table:

1. **Load data folder…** reads a folder with one file per analysis, asking for
   the instrument format (Agilent, ThermoFisher; FIN2 is recognised by its
   files). **Update** reads the folder again for analyses added since, keeping
   the edits to those already loaded. **Clear** starts over.
2. **Reference materials**: click an analysis' *group* cell to tag it, either
   together with every analysis sharing its name prefix (`BP - 01`, `MDC (2)`)
   or on its own. **References…** lists the tagged groups and what each is used
   for: fractionation standard, mass-bias standard, or neither (reference
   glasses default to neither).
3. **Method** (the button naming it): the decay system and the channel of each
   isotope (P, D, d), with the isotope a channel measures when it stands in for
   another (Hf178 for Hf177), or concentration mode with its internal standard
   and that element's concentration in the unknowns (from a mineral's
   stoichiometry or in wt%).
4. **Interferences…**: isobaric corrections per isotope, poly-isotopic through
   a proxy channel or mono-isotopic through a metal/oxide pair. The ratio KJ will
   apply is shown and checked against IsoplotR's constants, and pairings that
   cannot be right (different element, different reaction-cell mass shift) are
   flagged in red.
5. **Options…**: polynomial orders of the blank, drift and down-hole fits, and
   the pulse/analog cutoff.
6. **Process**, then **Export results…** as `.csv` (averaged ratios, or
   concentrations) or as an IsoplotR `.json`. **Export internal isochrons…**
   writes the age and initial ratio of every analysis's internal isochron to a
   `.csv`, like the TUI's "Internal isochrons" export.

On the plots, drag the blank and signal window edges or the t0 line,
Ctrl-drag to add a window, click a window and press Delete to remove it, and
double-click a point to flag it as an outlier. **Channels…** chooses which
count rates are drawn, **+ heatbars** shows them as one bar per channel whose
opacity is the count rate above the blank, **+ ratio plot** adds ratio panels,
and the internal isochron panel shows raw count ratios before processing.
Afterwards it shows KJ's internal isochron (`KJ.internochron`) with its age,
drawn like the TUI's plot: from the origin, with the concordia for U-Pb. For
U-Pb, the "Concordia" view zooms to the points instead.

## Scripting

The dashboard is a view of a `KJgui.Session`, which can be driven without a
window, and the plot recipes work on any `KJ.Sample`:

```julia
using KJgui, KJ, GLMakie
s = KJgui.Session()
KJgui.load!(s, "path/to/Lu-Hf")
KJgui.tag!(s, 1, "BP")                         # analysis 1 and its prefix group
wait(KJgui.process!(s))
sampleplot(s.sample[]; fit = s.fit[], method = s.method[])
```

## Walkthrough

[![The interference-corrections panel over the dashboard](assets/interferences.png)](assets/walkthrough.mp4)

A [recorded run through the dashboard](assets/walkthrough.mp4).

## Development

```julia
using Pkg
Pkg.test("KJgui")
```

`src/model.jl` holds the session and everything KJ-specific; `src/recipes.jl`
the plot recipes; `src/ui/` the dashboard, one file per part.
