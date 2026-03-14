"""
Headless export script: initialize model, run N steps, call export_all.

Uses CairoMakie (NOT GLMakie) for headless SVG/PNG rendering.
Only one Makie backend can be active per process — this script uses Cairo,
while run_simulation.jl uses GL.

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run_export.jl config/export/pobiedziska-baseline.yml
    make sim CONFIG=config/export/pobiedziska-frames.yml

Usage (legacy ENV vars — still supported):
    LOCATION=strzelno STEPS=100 SEED=42 mise exec -- julia --project=. scripts/run_export.jl
"""

# CairoMakie MUST be loaded before any other Makie backend
using CairoMakie
using OSMMakie
using LightOSM
using Agents
using Dates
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
include(joinpath(EXPORT_DIR, "export_frame.jl"))

# ── Configuration: scenario YAML (ARGS[1] / CONFIG env) or legacy ENV vars ──
config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

if config_path !== nothing
    # Scenario YAML mode — single file defines the full run
    cfg, scenario = load_scenario(config_path)
    steps = get(scenario, "total_steps", 80)
    seed = get(scenario, "seed", 42)
    frames_mode = get(scenario, "frames", false) == true
    frame_res = string(get(scenario, "resolution", 1080))
    frame_size = lowercase(frame_res) == "4k" ? 3840 : parse(Int, frame_res)
    @info "Loaded scenario" path=config_path location=cfg.location_key steps=steps
else
    # Legacy ENV fallback
    location = get(ENV, "LOCATION", "pobiedziska")
    steps = parse(Int, get(ENV, "STEPS", "80"))
    seed = parse(Int, get(ENV, "SEED", "42"))
    bus_budget = parse(Float64, get(ENV, "BUS_BUDGET", "100000"))
    frames_mode = get(ENV, "FRAMES", "") != ""
    frame_res = lowercase(get(ENV, "RES", "1080"))
    frame_size = frame_res == "4k" ? 3840 : parse(Int, frame_res)
    max_agents = parse(Int, get(ENV, "MAX_AGENTS", "0"))

    cfg = load_config(location)
    cfg.bus_budget = bus_budget
    if max_agents > 0
        cfg.max_agents = max_agents
    end

    # Dynamic budget: activated when any formula ENV var is set.
    if haskey(ENV, "BUS_BUDGET_BASE") || haskey(ENV, "BUS_BUDGET_PER_CAPITA") || haskey(ENV, "BUS_BUDGET_PER_PASSENGER")
        cfg.bus_budget_base = parse(Float64, get(ENV, "BUS_BUDGET_BASE", "80000"))
        cfg.bus_budget_per_capita = parse(Float64, get(ENV, "BUS_BUDGET_PER_CAPITA", "15"))
        cfg.bus_budget_per_passenger = parse(Float64, get(ENV, "BUS_BUDGET_PER_PASSENGER", "10"))
        cfg.bus_budget_dynamic = true
        cfg.bus_budget = cfg.bus_budget_base
        @info "Dynamic budget enabled" base=cfg.bus_budget_base per_capita=cfg.bus_budget_per_capita per_passenger=cfg.bus_budget_per_passenger
    end
end

@info "Headless export" location=cfg.location_key steps=steps seed=seed bus_budget=cfg.bus_budget frames=frames_mode resolution=frame_size max_agents=cfg.max_agents

# Frame mode: accelerate growth 5× (0.05/step) and time display 10×
# so each step ≈ 2.5 years visually — makes animation dynamics clearly visible.
frame_time_multiplier = 1.0
if frames_mode
    # Only override if not already set by scenario YAML
    if cfg.growth_rate_per_step == 0.01
        cfg.growth_rate_per_step = 0.05
    end
    frame_time_multiplier = 10.0
    @info "Frame mode overrides" growth_rate=cfg.growth_rate_per_step time_multiplier=frame_time_multiplier
end

model = initialize_model(; seed=seed, cfg=cfg)

# Load OSM graph for map rendering (CairoMakie compatible)
osm_path = joinpath(@__DIR__, "..", "data", "$(cfg.location_key).json")
osm_graph = graph_from_file(osm_path;
    graph_type = :light,
    weight_type = :distance,
    precompute_dijkstra_states = false
)

# Output base directory
output_base = joinpath(@__DIR__, "..", "output")

# For frames mode: create timestamped output dir (same structure as export_all)
# so frames land inside e.g. output/pobiedziska/20260314_120000-000080/frames/
if frames_mode
    timestamp = Dates.format(Dates.now(), "yyyymmdd_HHMMSS")
    step_padded = lpad(steps, 6, '0')
    output_dir = joinpath(output_base, cfg.location_key, "$(timestamp)-$(step_padded)")
    frames_dir = joinpath(output_dir, "frames")
    mkpath(frames_dir)
    @info "Animation mode: rendering frames to $frames_dir"
else
    frames_dir = ""
    output_dir = ""
end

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
    pop = round(Int, model.metrics_history[:population][end])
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

    # Render animation frame after each step
    if frames_mode
        t_frame = time_ns()
        export_frame(model, frames_dir, i; osm_graph=osm_graph, resolution=frame_size,
                     time_multiplier=frame_time_multiplier)
        frame_ms = (time_ns() - t_frame) / 1e6
        @info "  Frame $i rendered ($(round(frame_ms, digits=1)) ms)"
    end
end
avg_ms = round(sum(step_times) / length(step_times), digits=1)
max_ms = round(maximum(step_times), digits=1)
min_ms = round(minimum(step_times), digits=1)
@info "Step timing" avg_ms=avg_ms min_ms=min_ms max_ms=max_ms total_s=round(sum(step_times)/1000, digits=1)

if frames_mode
    # Stitch frames into MP4 via ffmpeg (output alongside frames in timestamped dir)
    mp4_path = joinpath(output_dir, "population_transport.mp4")
    frame_pattern = joinpath(frames_dir, "population_transport_%04d.png")
    ffmpeg_cmd = `ffmpeg -y -framerate 10 -start_number 1
        -i $frame_pattern
        -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p
        $mp4_path`
    @info "Stitching frames into MP4..." output=mp4_path
    run(ffmpeg_cmd)
    println("\nAnimation complete: $mp4_path")
    println("Frames: $frames_dir")
else
    # Export everything (normal mode)
    output_dir = export_all(model, osm_graph;
        base_dir=output_base)
    println("\nExport complete: $output_dir")
end
