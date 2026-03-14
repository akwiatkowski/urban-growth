"""
Budget sensitivity sweep: run the simulation at 9 budget levels to find
the "sweet spot" where additional transit spending yields diminishing returns.

ENHANCED mode: adds a second pass zooming around the knee point
with 5 additional levels at ±20% in 10% steps, and a mode stability panel.

Produces:
1. 4-panel chart (SVG+PNG): budget vs bus_mode_share, satisfaction, energy_per_capita, coverage
   (5-panel in enhanced mode: adds mode stability over time)
2. Summary table (Markdown)
3. Identifies the "knee" of the Pareto frontier (point of diminishing returns)
4. Reports: min budget for >10% transit share, budget for >50% transit (or "not achievable")

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run_budget_sweep.jl config/sweep/pobiedziska-enhanced.yml

Usage (legacy ENV vars — still supported):
    ENHANCED=1 LOCATION=pobiedziska STEPS=40 mise exec -- julia --project=. scripts/run_budget_sweep.jl
"""

using CairoMakie
using UrbanGrowth
using Agents

# ── Configuration: scenario YAML or legacy ENV vars ──────────────────────────
config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

if config_path !== nothing
    _, scenario = load_scenario(config_path)
    location = get(scenario, "location", "pobiedziska")
    steps = get(scenario, "total_steps", 40)
    seed = get(scenario, "seed", 42)
    sweep_cfg = get(scenario, "sweep", Dict())
    enhanced = get(sweep_cfg, "enhanced", false) == true
else
    location = get(ENV, "LOCATION", "pobiedziska")
    steps = parse(Int, get(ENV, "STEPS", "40"))
    seed = parse(Int, get(ENV, "SEED", "42"))
    enhanced = get(ENV, "ENHANCED", "") != ""
end

# ── Single simulation run → results dict ─────────────────────────────────────

function _run_sweep_level(budget::Float64, location::String, steps::Int, seed::Int)
    cfg = load_config(location)
    cfg.bus_budget = budget
    model = initialize_model(; seed=seed, cfg=cfg)

    for _ in 1:steps
        Agents.step!(model, 1)
    end

    h = model.metrics_history
    pop = h[:population][end]
    bus = h[:mode_bus][end]

    # Transit coverage: fraction of populated cells with transit_score > 0.1
    grid = model.zone_grid
    populated = 0
    covered = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        p.population > 0 || continue
        populated += 1
        p.transit_score > 0.1 && (covered += 1)
    end

    # Non-car mode share: bus + walk + cycle + train
    non_car = h[:mode_bus][end] + h[:mode_walk][end] + h[:mode_cycle][end] + h[:mode_train][end]
    non_car_pct = pop > 0 ? non_car / pop * 100.0 : 0.0

    return Dict{Symbol, Any}(
        :budget => budget,
        :bus_mode_share => pop > 0 ? bus / pop * 100.0 : 0.0,
        :non_car_share => non_car_pct,
        :avg_satisfaction => h[:avg_satisfaction][end],
        :energy_per_capita => h[:energy_per_capita][end],
        :transit_coverage => populated > 0 ? covered / populated * 100.0 : 0.0,
        :avg_commute => h[:avg_commute][end],
        :active_routes => h[:bus_routes_active][end],
        :stability_history => copy(h[:mode_stability]),
    )
end

# ── Pass 1: Coarse sweep ─────────────────────────────────────────────────────

budgets = Float64[0, 25_000, 50_000, 75_000, 100_000, 150_000, 200_000, 300_000, 500_000]

@info "Budget sensitivity sweep" location=location steps=steps enhanced=enhanced budgets=budgets

all_results = Dict{Symbol, Any}[]
for budget in budgets
    @info "Running budget level" budget=budget
    r = _run_sweep_level(budget, location, steps, seed)
    push!(all_results, r)
    @info "Completed" budget=budget bus_share=round(r[:bus_mode_share], digits=1) satisfaction=round(r[:avg_satisfaction], digits=3)
end

# ── Find knee of curve (point of maximum curvature) ──────────────────────────

function _find_knee(x, y)
    length(x) < 3 && return 1
    x_norm = (x .- minimum(x)) ./ max(maximum(x) - minimum(x), 1e-10)
    y_norm = (y .- minimum(y)) ./ max(maximum(y) - minimum(y), 1e-10)
    max_curv = 0.0
    knee_idx = 1
    for i in 2:(length(x) - 1)
        d2 = (y_norm[i+1] - 2*y_norm[i] + y_norm[i-1]) /
             max((x_norm[i+1] - x_norm[i-1])^2 / 4, 1e-10)
        if abs(d2) > max_curv
            max_curv = abs(d2)
            knee_idx = i
        end
    end
    return knee_idx
end

budgets_vec = Float64[r[:budget] for r in all_results]
bus_shares = Float64[r[:bus_mode_share] for r in all_results]
knee_idx = _find_knee(budgets_vec, bus_shares)
knee_budget = round(Int, budgets_vec[knee_idx])

# ── Pass 2: Enhanced zoom around knee ────────────────────────────────────────

if enhanced
    # 5 additional levels: knee ± 20% in 10% steps
    zoom_factors = [-0.2, -0.1, 0.0, 0.1, 0.2]
    zoom_budgets = unique(round.(Int, knee_budget .* (1.0 .+ zoom_factors)))
    # Remove duplicates with existing budgets
    zoom_budgets = filter(b -> !(Float64(b) in budgets_vec) && b > 0, zoom_budgets)

    @info "Enhanced pass: zooming around knee" knee_budget=knee_budget zoom_budgets=zoom_budgets

    for budget in zoom_budgets
        @info "Running zoom level" budget=budget
        r = _run_sweep_level(Float64(budget), location, steps, seed)
        push!(all_results, r)
        @info "Completed zoom" budget=budget bus_share=round(r[:bus_mode_share], digits=1)
    end

    # Re-sort by budget and recompute knee
    sort!(all_results, by=r -> r[:budget])
    budgets_vec = Float64[r[:budget] for r in all_results]
    bus_shares = Float64[r[:bus_mode_share] for r in all_results]
    knee_idx = _find_knee(budgets_vec, bus_shares)
    knee_budget = round(Int, budgets_vec[knee_idx])
end

# ── Threshold analysis ───────────────────────────────────────────────────────

# Min budget for >10% transit share
min_10pct = nothing
for r in all_results
    if r[:bus_mode_share] > 10.0
        min_10pct = round(Int, r[:budget])
        break
    end
end

# Budget for >50% transit (may not be achievable)
min_50pct = nothing
for r in all_results
    if r[:bus_mode_share] > 50.0
        min_50pct = round(Int, r[:budget])
        break
    end
end

# ── Charts ───────────────────────────────────────────────────────────────────

n_panels = enhanced ? 5 : 4
fig_height = enhanced ? 1600 : 1200
fig = Figure(size = (1800, fig_height), fontsize = 14)

budgets_k = budgets_vec ./ 1000
sats = Float64[r[:avg_satisfaction] for r in all_results]
epcs = Float64[r[:energy_per_capita] for r in all_results]
covs = Float64[r[:transit_coverage] for r in all_results]

# Panel 1: Bus mode share
ax1 = Axis(fig[1, 1], xlabel = "Budget (k PLN)", ylabel = "Bus Mode Share (%)",
           title = "Transit Mode Share")
lines!(ax1, budgets_k, bus_shares, linewidth = 2, color = :dodgerblue)
scatter!(ax1, budgets_k, bus_shares, markersize = 8, color = :dodgerblue)
vlines!(ax1, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 2: Satisfaction
ax2 = Axis(fig[1, 2], xlabel = "Budget (k PLN)", ylabel = "Avg Satisfaction",
           title = "Resident Satisfaction")
lines!(ax2, budgets_k, sats, linewidth = 2, color = :green)
scatter!(ax2, budgets_k, sats, markersize = 8, color = :green)
vlines!(ax2, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 3: Energy per capita
ax3 = Axis(fig[2, 1], xlabel = "Budget (k PLN)", ylabel = "kWh per capita",
           title = "Transport Energy Intensity")
lines!(ax3, budgets_k, epcs, linewidth = 2, color = :orange)
scatter!(ax3, budgets_k, epcs, markersize = 8, color = :orange)
vlines!(ax3, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 4: Transit coverage
ax4 = Axis(fig[2, 2], xlabel = "Budget (k PLN)", ylabel = "Coverage (%)",
           title = "Transit Coverage (populated cells)")
lines!(ax4, budgets_k, covs, linewidth = 2, color = :purple)
scatter!(ax4, budgets_k, covs, markersize = 8, color = :purple)
vlines!(ax4, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 5 (enhanced only): Mode stability over time for knee budget run
if enhanced
    ax5 = Axis(fig[3, 1:2], xlabel = "Step", ylabel = "Mode Stability",
               title = "Mode Stability at Sweet Spot ($(knee_budget) PLN)")
    # Find the result closest to knee budget
    knee_result = all_results[knee_idx]
    stability = knee_result[:stability_history]
    if !isempty(stability)
        lines!(ax5, 1:length(stability), stability, linewidth = 2, color = :teal)
        hlines!(ax5, [0.6], color = :red, linestyle = :dash, linewidth = 1,
                label = "Threshold (0.6)")
        axislegend(ax5, position = :rb)
    end
end

# Supertitle
mode_label = enhanced ? " [ENHANCED]" : ""
Label(fig[0, :], "Budget Sensitivity Analysis — $(location) ($(steps) steps)$(mode_label)",
      fontsize = 18, font = :bold)
footer_row = enhanced ? 4 : 3
Label(fig[footer_row, :], "Red dashed = sweet spot ($(knee_budget) PLN/year)",
      fontsize = 12, color = :red)

# Save
output_dir = joinpath(@__DIR__, "..", "output", location, "budget_sweep")
mkpath(output_dir)
save(joinpath(output_dir, "budget_sweep.svg"), fig)
save(joinpath(output_dir, "budget_sweep.png"), fig; px_per_unit = 2)

# ── Summary table (Markdown) ────────────────────────────────────────────────

summary_path = joinpath(output_dir, "budget_sweep_summary.md")
open(summary_path, "w") do io
    println(io, "# Budget Sensitivity Analysis: $(location)")
    println(io)

    println(io, "| Budget (PLN) | Bus Share (%) | Non-Car (%) | Satisfaction | Energy/cap (kWh) | Coverage (%) | Routes | Avg Commute (min) |")
    println(io, "|-------------|--------------|------------|-------------|------------------|-------------|--------|------------------|")
    for (i, r) in enumerate(all_results)
        b = round(Int, r[:budget])
        bs = round(r[:bus_mode_share], digits=1)
        nc = round(r[:non_car_share], digits=1)
        sat = round(r[:avg_satisfaction], digits=3)
        epc = round(r[:energy_per_capita], digits=3)
        cov = round(r[:transit_coverage], digits=1)
        ar = round(Int, r[:active_routes])
        ac = round(r[:avg_commute], digits=1)
        marker = i == knee_idx ? " **<--**" : ""
        println(io, "| $b | $bs | $nc | $sat | $epc | $cov | $ar | $ac |$marker")
    end

    println(io)
    println(io, "## Thresholds")
    println(io)
    println(io, "- **Sweet spot**: $(knee_budget) PLN/year — best marginal return on transit investment")
    t10 = min_10pct !== nothing ? "$(min_10pct) PLN/year" : "not achieved in sweep range"
    println(io, "- **>10% transit share**: $t10")
    t50 = min_50pct !== nothing ? "$(min_50pct) PLN/year" : "not achieved in sweep range"
    println(io, "- **>50% transit share**: $t50")
end

@info "Budget sweep complete" output_dir=output_dir knee_budget=knee_budget min_10pct=min_10pct min_50pct=min_50pct
println("\nSweet spot: $(knee_budget) PLN/year")
println("Results: $output_dir")
