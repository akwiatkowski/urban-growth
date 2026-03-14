"""
Interactive dashboard task — launches GLMakie visualization.
"""

# Visualization modules (loaded separately to keep core module lightweight)
const VIS_DIR_DASH = joinpath(@__DIR__, "..", "..", "src", "visualization")

include(joinpath(VIS_DIR_DASH, "road_rendering.jl"))
include(joinpath(VIS_DIR_DASH, "map_view.jl"))
include(joinpath(VIS_DIR_DASH, "land_overlay.jl"))
include(joinpath(VIS_DIR_DASH, "bus_routes.jl"))
include(joinpath(VIS_DIR_DASH, "metrics_panel.jl"))
include(joinpath(VIS_DIR_DASH, "stop_inspector.jl"))
include(joinpath(VIS_DIR_DASH, "geo_features.jl"))
include(joinpath(VIS_DIR_DASH, "dashboard.jl"))

function run_dashboard_task(cfg::Union{SimConfig,Nothing}, scenario::Dict)
    if cfg !== nothing
        seed = get(scenario, "seed", 42)
        @info "Initializing Urban Growth simulation..." location=cfg.location_key
        model = initialize_model(; seed=seed, cfg=cfg)
    else
        # Legacy ENV fallback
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
end
