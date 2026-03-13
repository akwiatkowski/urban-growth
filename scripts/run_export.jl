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

# Road rendering (needs Makie backend for lines!)
include(joinpath(VIS_DIR, "road_rendering.jl"))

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
include(joinpath(EXPORT_DIR, "export_schematic.jl"))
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

# Run simulation with per-step timing
@info "Running simulation..." total_steps=steps
step_times = Float64[]
for i in 1:steps
    t0 = time_ns()
    Agents.step!(model, 1)
    dt_ms = (time_ns() - t0) / 1e6

    # Agent step time = total - model step phases
    timings_now = model.step_timings
    model_ms = sum(values(timings_now))
    agent_ms = dt_ms - model_ms
    timings_now[:agents] = agent_ms

    push!(step_times, dt_ms)
    pop = Int(model.metrics_history[:population][end])
    sat = round(model.metrics_history[:avg_satisfaction][end], digits=3)
    is_optim = (i % model.config.bus_reoptimize_interval == 0) ? " [route optimization]" : ""

    # Show per-phase timing breakdown from model step
    timings = model.step_timings
    parts = String[]
    for (k, v) in sort(collect(timings), by=p->-p[2])
        v > 0.5 && push!(parts, "$(k)=$(round(v, digits=1))ms")
    end
    breakdown = isempty(parts) ? "" : "  [$(join(parts, ", "))]"
    @info "Step $i/$steps ($(round(dt_ms, digits=1)) ms$is_optim)$breakdown" population=pop satisfaction=sat
end
avg_ms = round(sum(step_times) / length(step_times), digits=1)
max_ms = round(maximum(step_times), digits=1)
min_ms = round(minimum(step_times), digits=1)
@info "Step timing" avg_ms=avg_ms min_ms=min_ms max_ms=max_ms total_s=round(sum(step_times)/1000, digits=1)

# Export everything
output_dir = export_all(model, osm_graph;
    base_dir=joinpath(@__DIR__, "..", "output"))
println("\nExport complete: $output_dir")
