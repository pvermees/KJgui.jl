# Small UI building blocks shared by the panels and dialogs.

const MUTED_COLOR = RGBf(0.42, 0.42, 0.42)
const BAD_COLOR = RGBf(0.75, 0.10, 0.10)
const GOOD_COLOR = RGBf(0.20, 0.45, 0.20)

status_color(level::Symbol) =
    level === :error ? BAD_COLOR : level === :warn ? RGBf(0.65, 0.40, 0.0) : MUTED_COLOR

"Show or hide a block (and its plot scene, for axes)."
set_visible!(block, visible::Bool) = visible ? Makie.unhide!(block) : Makie.hide!(block)

"A small grey explanatory paragraph that wraps to the width it is given."
hint!(pos, text; fontsize = 10) =
    Label(pos, text; fontsize, color = MUTED_COLOR, halign = :left, justification = :left,
          word_wrap = true, tellwidth = false)

"Bold section heading, left-aligned."
heading!(pos, text; fontsize = 12) =
    Label(pos, text; fontsize, font = :bold, halign = :left, tellwidth = false)

"Index of `value` in `options`, or `nothing` (Menu's \"no selection\")."
option_index(options, value) = findfirst(==(value), options)

"""
A Menu over `options` preselecting `current`, calling `f(choice)` when the user
picks a different option than the one selected.
"""
function choice_menu!(f, pos, options, current; searchable = false, kwargs...)
    menu = Menu(pos; options, default = option_index(options, current), searchable, kwargs...)
    # Compare with the last choice, not with `current`: menus that outlive one
    # pick (the format prompt's and the panels') must react when the user goes back
    # to the option they started with.
    selected = Ref{Any}(current)
    on(menu.selection) do choice
        (isnothing(choice) || choice == selected[]) && return
        selected[] = choice
        f(choice)
    end
    return menu
end

"A Button calling `f()` on every click."
function action_button!(f, pos, label; kwargs...)
    button = Button(pos; label, kwargs...)
    on(_ -> f(), button.clicks)
    return button
end

"""
Common behaviour of the dashboard's modal dialogs: a `modal` whose content is
rebuilt from the current state by `build!(dialog, layout)` whenever the dialog
opens, and while open whenever an observable it depends on changes (see
[`rebuild_on!`](@ref)). Building from state instead of patching widgets keeps
each dialog a plain function of what it shows.
"""
abstract type Dialog end

Base.isopen(d::Dialog) = isopen(d.modal)
rebuild!(d::Dialog) = (replace_content!(sf -> build!(d, sf.layout), d.modal); d)
Makie.open!(d::Dialog) = (rebuild!(d); open!(d.modal); d)
Makie.close!(d::Dialog) = (close!(d.modal); d)

"Rebuild `d` when any of `observables` changes while it is open."
rebuild_on!(d::Dialog, observables...) =
    onany((_...) -> (isopen(d) && rebuild!(d); nothing), observables...)

"""
Where the dashboard gets file system paths from: [`pick_folder`](@ref) and
[`pick_save_path`](@ref). [`NativeDialogs`](@ref) asks the user through the
system's dialogs; tests and scripted walkthroughs pass their own subtype.
"""
abstract type FileDialogs end

"The operating system's folder and save dialogs."
struct NativeDialogs <: FileDialogs end

"Folder picked in the native dialog, or `nothing` if cancelled."
function pick_folder(::NativeDialogs)
    path = Ref(Ptr{UInt8}())
    result = @ccall libnfd.NFD_PickFolder(C_NULL::Ptr{Cchar}, path::Ref{Ptr{UInt8}})::Cint
    return native_dialog_result(result, path)
end

"File path chosen in the native save dialog (`filter` like `\"csv,json\"`), or `nothing`."
function pick_save_path(::NativeDialogs, filter::AbstractString)
    path = Ref(Ptr{UInt8}())
    result = @ccall libnfd.NFD_SaveDialog(filter::Cstring, C_NULL::Ptr{Cchar},
                                          path::Ref{Ptr{UInt8}})::Cint
    return native_dialog_result(result, path)
end

function native_dialog_result(result::Cint, path)
    if result == 1
        chosen = unsafe_string(path[])
        # Free with NFD's own allocator: on Windows the DLL's C runtime heap
        # need not be the one `Libc.free` uses.
        @ccall libnfd.NFD_Free(path[]::Ptr{Cvoid})::Cvoid
        return chosen
    end
    result == 2 && return nothing   # cancelled
    error("native file dialog failed: " * unsafe_string(@ccall libnfd.NFD_GetError()::Cstring))
end
