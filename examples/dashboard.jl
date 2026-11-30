# Open the dashboard on the Lu-Hf test data. Run with `julia --threads=auto`.
using KJgui

gui = run_gui(path = joinpath(@__DIR__, "..", "test", "Lu-Hf"))
wait(gui.screen)
