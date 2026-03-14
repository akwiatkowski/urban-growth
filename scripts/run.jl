"""
Unified entry point: dispatches to task-specific functions based on scenario YAML.

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run.jl config/export/pobiedziska-baseline.yml
    make run CONFIG=config/export/pobiedziska-baseline.yml

Usage (legacy ENV vars — still supported, defaults to "export" task):
    LOCATION=strzelno STEPS=100 mise exec -- julia --project=. scripts/run.jl

The `task` field in the YAML selects which task to run:
  export    — headless simulation + SVG/PNG/JSON export (CairoMakie)
  sweep     — budget sensitivity analysis (CairoMakie)
  carfree   — car-free society analysis (CairoMakie)
  dashboard — interactive visualization (GLMakie)
  compare   — side-by-side policy comparison (GLMakie)

If the YAML has no `task` field, the task is inferred from the config directory name.
"""

using UrbanGrowth

# ── Determine config path and task ────────────────────────────────────────────

config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

"""Infer task from config directory name when YAML has no explicit `task` field."""
function _infer_task(path::String)
    dir = basename(dirname(path))
    mapping = Dict(
        "export" => "export", "sweep" => "sweep",
        "analysis" => "carfree", "dashboard" => "dashboard",
        "compare" => "compare",
    )
    return get(mapping, dir, "export")
end

if config_path !== nothing
    cfg, scenario = load_scenario(config_path)
    task = get(scenario, "task", _infer_task(config_path))
    @info "Loaded scenario" path=config_path task=task location=cfg.location_key
else
    # Legacy ENV fallback — task defaults to "export"
    task = get(ENV, "TASK", "export")
    cfg = nothing
    scenario = Dict{String, Any}()
end

# ── Load correct Makie backend ────────────────────────────────────────────────
# Julia allows only one Makie backend per process.
# CairoMakie (headless: export, sweep, carfree) vs GLMakie (interactive: dashboard, compare)

if task in ("dashboard", "compare")
    @eval using GLMakie
else
    @eval using CairoMakie
end

# ── Include and run task ──────────────────────────────────────────────────────

const TASKS_DIR = joinpath(@__DIR__, "tasks")

if task == "export"
    include(joinpath(TASKS_DIR, "export.jl"))
    run_export_task(cfg, scenario)
elseif task == "sweep"
    include(joinpath(TASKS_DIR, "sweep.jl"))
    run_sweep_task(cfg, scenario)
elseif task == "carfree"
    include(joinpath(TASKS_DIR, "carfree.jl"))
    run_carfree_task(cfg, scenario)
elseif task == "dashboard"
    include(joinpath(TASKS_DIR, "dashboard.jl"))
    run_dashboard_task(cfg, scenario)
elseif task == "compare"
    include(joinpath(TASKS_DIR, "compare.jl"))
    run_compare_task(cfg, scenario)
else
    error("Unknown task: $(task). Valid: export, sweep, carfree, dashboard, compare")
end
