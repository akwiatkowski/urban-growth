"""
Headless export script: initialize model, run N steps, call export_all.

Uses CairoMakie (NOT GLMakie) for headless SVG/PNG rendering.
Only one Makie backend can be active per process — this script uses Cairo,
while run_simulation.jl uses GL.

Environment variables:
- LOCATION: config name from config/<location>.yml (default: "pobiedziska")
- STEPS: number of simulation steps (default: 80)
- SEED:  random seed (default: 42)
- BUS_BUDGET: annual transit budget in PLN (default: 100000)

Usage:
    LOCATION=strzelno STEPS=100 SEED=42 mise exec -- julia --project=. scripts/run_export.jl
"""

# CairoMakie MUST be loaded before any other Makie backend
using CairoMakie
using OSMMakie
using LightOSM
using Agents
using UrbanGrowth

# Include export modules (not part of the main UrbanGrowth module to avoid
# Makie backend conflicts — these files use whichever Makie is active)
const EXPORT_DIR = joinpath(@__DIR__, "..", "src", "export")
const VIS_DIR = joinpath(@__DIR__, "..", "src", "visualization")

# land_overlay.jl has compute_land_colors() which is backend-agnostic
# but needs the Makie color types available
include(joinpath(VIS_DIR, "land_overlay.jl"))
include(joinpath(VIS_DIR, "bus_routes.jl"))
include(joinpath(VIS_DIR, "geo_features.jl"))

# Base layer for data maps (must be included before export_maps.jl)
include(joinpath(EXPORT_DIR, "base_layer.jl"))

# Raster utilities: Gaussian smoothing, data matrix builder, PNG-only save
include(joinpath(EXPORT_DIR, "raster_utils.jl"))

# Export modules
include(joinpath(EXPORT_DIR, "export_maps.jl"))
include(joinpath(EXPORT_DIR, "export_new_maps.jl"))
include(joinpath(EXPORT_DIR, "export_charts.jl"))
include(joinpath(EXPORT_DIR, "export_data.jl"))
include(joinpath(EXPORT_DIR, "export_report.jl"))
include(joinpath(EXPORT_DIR, "export_all.jl"))

# Parse environment variables
location = get(ENV, "LOCATION", "pobiedziska")
steps = parse(Int, get(ENV, "STEPS", "80"))
seed = parse(Int, get(ENV, "SEED", "42"))
bus_budget = parse(Float64, get(ENV, "BUS_BUDGET", "100000"))

@info "Headless export" location=location steps=steps seed=seed bus_budget=bus_budget

# Initialize model
cfg = load_config(location)
cfg.bus_budget = bus_budget
model = initialize_model(; seed=seed, cfg=cfg)

# Load OSM graph for map rendering (CairoMakie compatible)
osm_path = joinpath(@__DIR__, "..", "data", "$(cfg.location_key).json")
osm_graph = graph_from_file(osm_path;
    graph_type = :light,
    weight_type = :distance,
    precompute_dijkstra_states = false
)

# Run simulation with progress logging
@info "Running simulation..." total_steps=steps
for i in 1:steps
    Agents.step!(model, 1)
    if i % 20 == 0
        pop = Int(model.metrics_history[:population][end])
        sat = round(model.metrics_history[:avg_satisfaction][end], digits=3)
        @info "Step $i/$steps" population=pop satisfaction=sat
    end
end

# Export everything
output_dir = export_all(model, osm_graph;
    base_dir=joinpath(@__DIR__, "..", "output"))
println("\nExport complete: $output_dir")
