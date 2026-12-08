# Build the KJgui desktop bundle with AppBundler.
#
#   julia --project=app/meta app/meta/build.jl [--work-dir=DIR] [AppBundler build options…]
#
# for example, for this machine's relocatable .tar.gz:
#
#   julia --project=app/meta app/meta/build.jl --target-bundle=tarball
#
# The bundle lands in DIR/out (DIR defaults to app/build). Every other option goes
# to `AppBundler build` (`julia --project=app/meta -m AppBundler --help` lists them);
# this script sets `--build-dir` and `--force`.
#
# Why not `julia --project=app/meta -m AppBundler build app`? The app pulls KJgui in
# through `[sources] KJgui = {path = ".."}`, i.e. the whole repository, and
# AppBundler copies a path dependency verbatim. Built straight from the checkout,
# the bundle would carry `.git` and every earlier build under app/build, and with
# TMPDIR inside the checkout AppBundler would copy its staging dir into itself
# without end. So the files git would commit (tracked plus untracked, minus ignored)
# are copied to DIR/source first, and DIR/source/app is bundled from there. This
# needs a git checkout, and DIR must be git-ignored (app/build is) or outside it.
#
# app/Manifest.toml is git-ignored but copied too: the bundle contains the versions
# the app environment was resolved to (`Pkg.update()` in app). Without it,
# AppBundler resolves the environment itself.
#
# AppBundler stages the bundle (several GB) under TMPDIR: point TMPDIR somewhere
# roomy if /tmp is small.
import AppBundler

const REPO = dirname(dirname(@__DIR__))

# Repository files relative to `repo` that git would commit, plus the app
# environment's manifest; deleted and missing ones excluded.
function source_files(repo)
    files = readlines(`git -C $repo ls-files --cached --others --exclude-standard`)
    push!(files, joinpath("app", "Manifest.toml"))
    return filter(f -> ispath(joinpath(repo, f)), files)
end

function snapshot(repo, dest)
    rm(dest; recursive = true, force = true)
    for file in source_files(repo)
        target = joinpath(dest, file)
        mkpath(dirname(target))
        cp(joinpath(repo, file), target; follow_symlinks = false)
    end
    return dest
end

function build(args)
    i = findfirst(startswith("--work-dir="), args)
    work = abspath(isnothing(i) ? joinpath(REPO, "app", "build") :
                   split(popat!(args, i), '='; limit = 2)[2])
    source = snapshot(REPO, joinpath(work, "source"))
    out = mkpath(joinpath(work, "out"))
    @info "Bundling $(joinpath(source, "app")) into $out"
    AppBundler.main(["build", joinpath(source, "app"), "--build-dir", out, "--force", args...])
    foreach(println, filter(endswith(".tar.gz"), readdir(out; join = true)))
    return 0
end

build(collect(String, ARGS))
