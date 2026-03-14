"""
Policy comparison: run two simulations side-by-side with different transit budgets.

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run_policy_compare.jl config/compare/pobiedziska.yml

Usage (legacy ENV vars — still supported):
    mise exec -- julia --project=. scripts/run_policy_compare.jl
"""

using UrbanGrowth

include(joinpath(@__DIR__, "..", "src", "visualization", "map_view.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "land_overlay.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "bus_routes.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "metrics_panel.jl"))
include(joinpath(@__DIR__, "..", "src", "visualization", "dashboard.jl"))

using GLMakie

@info "Policy comparison: Low vs High transit budget"

# ── Configuration: scenario YAML or legacy ENV vars ──────────────────────────
config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

if config_path !== nothing
    _, scenario = load_scenario(config_path)
    location = get(scenario, "location", "pobiedziska")
    seed = get(scenario, "seed", 42)
    n_steps = get(scenario, "total_steps", 40)
    budget_low = Float64(get(scenario, "budget_low", 50_000))
    budget_high = Float64(get(scenario, "budget_high", 200_000))
else
    location = get(ENV, "LOCATION", "pobiedziska")
    seed = 42
    n_steps = 40
    budget_low = 50_000.0
    budget_high = 200_000.0
end

# Scenario A: Low transit budget
cfg_low = load_config(location)
cfg_low.bus_budget = budget_low

# Scenario B: High transit budget
cfg_high = load_config(location)
cfg_high.bus_budget = budget_high

@info "Initializing Scenario A (low budget)..."
model_low = initialize_model(seed=seed, cfg=cfg_low)

@info "Initializing Scenario B (high budget)..."
model_high = initialize_model(seed=seed, cfg=cfg_high)

@info "Running simulations for $n_steps steps..."
using Agents
for step in 1:n_steps
    Agents.step!(model_low, 1)
    Agents.step!(model_high, 1)

    if step % 10 == 0
        @info "Step $step / $n_steps"
    end
end

# Compare results
fig = Figure(size = (1200, 600), fontsize = 14)

low_k = round(Int, budget_low / 1000)
high_k = round(Int, budget_high / 1000)
Label(fig[0, 1:2], "Policy Comparison: Transit Budget Impact ($(n_steps) steps)",
      fontsize = 18)

# Population comparison
ax1 = Axis(fig[1, 1], title = "Population Growth", xlabel = "Step", ylabel = "Population")
lines!(ax1, model_low.metrics_history[:population], color = :red, label = "Low Budget ($(low_k)k)")
lines!(ax1, model_high.metrics_history[:population], color = :blue, label = "High Budget ($(high_k)k)")
axislegend(ax1)

# Sprawl comparison
ax2 = Axis(fig[1, 2], title = "Sprawl Index", xlabel = "Step", ylabel = "Index")
lines!(ax2, model_low.metrics_history[:sprawl_index], color = :red, label = "Low Budget")
lines!(ax2, model_high.metrics_history[:sprawl_index], color = :blue, label = "High Budget")
axislegend(ax2)

# Commute comparison
ax3 = Axis(fig[2, 1], title = "Average Commute Time", xlabel = "Step", ylabel = "Minutes")
lines!(ax3, model_low.metrics_history[:avg_commute], color = :red, label = "Low Budget")
lines!(ax3, model_high.metrics_history[:avg_commute], color = :blue, label = "High Budget")
axislegend(ax3)

# Satisfaction comparison
ax4 = Axis(fig[2, 2], title = "Average Satisfaction", xlabel = "Step", ylabel = "Score")
lines!(ax4, model_low.metrics_history[:avg_satisfaction], color = :red, label = "Low Budget")
lines!(ax4, model_high.metrics_history[:avg_satisfaction], color = :blue, label = "High Budget")
axislegend(ax4)

display(fig)

if !isinteractive()
    @info "Press Ctrl+C to exit"
    wait(fig.scene)
end
