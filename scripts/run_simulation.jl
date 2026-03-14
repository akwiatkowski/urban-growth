"""
Main entry point: initialize the model and launch the interactive dashboard.

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run_simulation.jl config/dashboard/pobiedziska.yml

Usage (legacy ENV vars — still supported):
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

# ── Configuration: scenario YAML or legacy ENV vars ──────────────────────────
config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

if config_path !== nothing
    cfg, scenario = load_scenario(config_path)
    seed = get(scenario, "seed", 42)
    @info "Initializing Urban Growth simulation..." location=cfg.location_key
    model = initialize_model(; seed=seed, cfg=cfg)
else
    location = get(ENV, "LOCATION", "pobiedziska")
    @info "Initializing Urban Growth simulation..." location=location
    model = initialize_model(; location=location)
end

@info "Launching dashboard..."
fig, screen = run_dashboard(model)

# Keep the script alive while the window is open
if !isinteractive()
    @info "Press Ctrl+C to exit"
    wait(screen)
end
