"""
Budget sensitivity sweep: run the simulation at 9 budget levels to find
the "sweet spot" where additional transit spending yields diminishing returns.

Produces:
1. 4-panel chart (SVG+PNG): budget vs bus_mode_share, satisfaction, energy_per_capita, coverage
2. Summary table (Markdown)
3. Identifies the "knee" of the Pareto frontier (point of diminishing returns)

Usage:
    LOCATION=pobiedziska STEPS=40 mise exec -- julia --project=. scripts/run_budget_sweep.jl
"""

using CairoMakie
using UrbanGrowth
using Agents

# Parse environment
location = get(ENV, "LOCATION", "pobiedziska")
steps = parse(Int, get(ENV, "STEPS", "40"))
seed = parse(Int, get(ENV, "SEED", "42"))

# Budget levels to test (PLN/year)
budgets = [0, 25_000, 50_000, 75_000, 100_000, 150_000, 200_000, 300_000, 500_000]

@info "Budget sensitivity sweep" location=location steps=steps budgets=budgets

# Results storage
results = Dict{Symbol, Vector{Float64}}(
    :budget => Float64[],
    :bus_mode_share => Float64[],
    :avg_satisfaction => Float64[],
    :energy_per_capita => Float64[],
    :transit_coverage => Float64[],
    :avg_commute => Float64[],
    :active_routes => Float64[],
)

for budget in budgets
    @info "Running budget level" budget=budget

    cfg = load_config(location)
    cfg.bus_budget = Float64(budget)
    model = initialize_model(; seed=seed, cfg=cfg)

    # Run simulation
    for i in 1:steps
        Agents.step!(model, 1)
    end

    h = model.metrics_history
    pop = h[:population][end]
    bus = h[:mode_bus][end]

    push!(results[:budget], Float64(budget))
    push!(results[:bus_mode_share], pop > 0 ? bus / pop * 100.0 : 0.0)
    push!(results[:avg_satisfaction], h[:avg_satisfaction][end])
    push!(results[:energy_per_capita], h[:energy_per_capita][end])
    push!(results[:avg_commute], h[:avg_commute][end])
    push!(results[:active_routes], h[:bus_routes_active][end])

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
    push!(results[:transit_coverage], populated > 0 ? covered / populated * 100.0 : 0.0)

    @info "Completed" budget=budget bus_share=round(results[:bus_mode_share][end], digits=1) satisfaction=round(results[:avg_satisfaction][end], digits=3)
end

# ── Find knee of curve (point of maximum curvature) ──────────────────────────
# Simple method: normalize axes, find point with maximum second derivative

function _find_knee(x, y)
    length(x) < 3 && return 1
    # Normalize both axes to [0, 1]
    x_norm = (x .- minimum(x)) ./ max(maximum(x) - minimum(x), 1e-10)
    y_norm = (y .- minimum(y)) ./ max(maximum(y) - minimum(y), 1e-10)

    # Second derivative (discrete)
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

knee_idx = _find_knee(results[:budget], results[:bus_mode_share])
knee_budget = round(Int, results[:budget][knee_idx])

# ── 4-panel chart ────────────────────────────────────────────────────────────

fig = Figure(size = (1800, 1200), fontsize = 14)

budgets_k = results[:budget] ./ 1000  # Show in thousands of PLN

# Panel 1: Bus mode share
ax1 = Axis(fig[1, 1], xlabel = "Budget (k PLN)", ylabel = "Bus Mode Share (%)",
           title = "Transit Mode Share")
lines!(ax1, budgets_k, results[:bus_mode_share], linewidth = 2, color = :dodgerblue)
scatter!(ax1, budgets_k, results[:bus_mode_share], markersize = 8, color = :dodgerblue)
vlines!(ax1, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 2: Satisfaction
ax2 = Axis(fig[1, 2], xlabel = "Budget (k PLN)", ylabel = "Avg Satisfaction",
           title = "Resident Satisfaction")
lines!(ax2, budgets_k, results[:avg_satisfaction], linewidth = 2, color = :green)
scatter!(ax2, budgets_k, results[:avg_satisfaction], markersize = 8, color = :green)
vlines!(ax2, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 3: Energy per capita
ax3 = Axis(fig[2, 1], xlabel = "Budget (k PLN)", ylabel = "kWh per capita",
           title = "Transport Energy Intensity")
lines!(ax3, budgets_k, results[:energy_per_capita], linewidth = 2, color = :orange)
scatter!(ax3, budgets_k, results[:energy_per_capita], markersize = 8, color = :orange)
vlines!(ax3, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Panel 4: Transit coverage
ax4 = Axis(fig[2, 2], xlabel = "Budget (k PLN)", ylabel = "Coverage (%)",
           title = "Transit Coverage (populated cells)")
lines!(ax4, budgets_k, results[:transit_coverage], linewidth = 2, color = :purple)
scatter!(ax4, budgets_k, results[:transit_coverage], markersize = 8, color = :purple)
vlines!(ax4, [knee_budget / 1000], color = :red, linestyle = :dash, linewidth = 1)

# Supertitle
Label(fig[0, :], "Budget Sensitivity Analysis — $(location) ($(steps) steps)",
      fontsize = 18, font = :bold)
Label(fig[3, :], "Red dashed = sweet spot ($(knee_budget) PLN/year)",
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
    println(io, "| Budget (PLN) | Bus Share (%) | Satisfaction | Energy/cap (kWh) | Coverage (%) | Routes | Avg Commute (min) |")
    println(io, "|-------------|--------------|-------------|------------------|-------------|--------|------------------|")
    for i in eachindex(budgets)
        b = round(Int, results[:budget][i])
        bs = round(results[:bus_mode_share][i], digits=1)
        sat = round(results[:avg_satisfaction][i], digits=3)
        epc = round(results[:energy_per_capita][i], digits=3)
        cov = round(results[:transit_coverage][i], digits=1)
        ar = round(Int, results[:active_routes][i])
        ac = round(results[:avg_commute][i], digits=1)
        marker = i == knee_idx ? " **<--**" : ""
        println(io, "| $b | $bs | $sat | $epc | $cov | $ar | $ac |$marker")
    end
    println(io)
    println(io, "**Sweet spot**: $(knee_budget) PLN/year — best marginal return on transit investment.")
end

@info "Budget sweep complete" output_dir=output_dir knee_budget=knee_budget
println("\nSweet spot: $(knee_budget) PLN/year")
println("Results: $output_dir")
