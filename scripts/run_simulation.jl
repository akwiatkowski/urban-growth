"""
Main entry point: initialize the model and launch the interactive dashboard.

Usage:
    mise exec -- julia --project=. scripts/run_simulation.jl
    LOCATION=strzelno mise exec -- julia --project=. scripts/run_simulation.jl
"""

using GLMakie  # Must be loaded before including visualization modules
using UrbanGrowth

# Visualization modules (loaded separately to keep core module lightweight)
include(joinpath(@__DIR__, "..", "src", "visualization", "road_rendering.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "map_view.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "land_overlay.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "bus_routes.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "metrics_panel.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "stop_inspector.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "geo_features.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "dashboard.jl"))

location = get(ENV, "LOCATION", "pobiedziska")
@info "Initializing Urban Growth simulation..." location=location
model = initialize_model(; location=location)

@info "Launching dashboard..."
fig, screen = run_dashboard(model)

# Keep the script alive while the window is open
if !isinteractive()
    @info "Press Ctrl+C to exit"
    wait(screen)
end
