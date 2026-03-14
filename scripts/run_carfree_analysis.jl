"""
Car-free analysis: two-stage exploration of what makes a car-free rural society possible.

Stage 1: Broad sweep — 6 parameters × 5 values each = 30 quick runs (20 steps).
         Rank parameters by marginal impact on non-car mode share.

Stage 2: Deep runs — top 10 combos from Stage 1 + 3 policy packages, 80 steps each.
         Full time-series analysis of mode split, energy, satisfaction.

Output (all three formats):
- JSON: full results dict for further analysis
- Markdown: summary table + sensitivity ranking + policy comparison
- SVG/PNG: tornado diagram, time-series, heatmap, energy comparison

Usage (scenario YAML — preferred):
    mise exec -- julia --project=. scripts/run_carfree_analysis.jl config/analysis/pobiedziska-carfree.yml

Usage (legacy ENV vars — still supported):
    LOCATION=pobiedziska mise exec -- julia --project=. scripts/run_carfree_analysis.jl
"""

using CairoMakie
using UrbanGrowth
using Agents
using JSON

# ── Configuration: scenario YAML or legacy ENV vars ──────────────────────────
config_path = length(ARGS) >= 1 ? ARGS[1] : get(ENV, "CONFIG", nothing)

# Scenario dict for YAML-sourced sweep_params and policy_packages (may be empty)
_scenario = Dict{String, Any}()

if config_path !== nothing
    _, _scenario = load_scenario(config_path)
    location = get(_scenario, "location", "pobiedziska")
    steps_s1 = get(_scenario, "stage1_steps", 20)
    steps_s2 = get(_scenario, "stage2_steps", 80)
    seed = get(_scenario, "seed", 42)
else
    location = get(ENV, "LOCATION", "pobiedziska")
    steps_s1 = parse(Int, get(ENV, "STEPS_STAGE1", "20"))
    steps_s2 = parse(Int, get(ENV, "STEPS_STAGE2", "80"))
    seed = parse(Int, get(ENV, "SEED", "42"))
end

output_dir = joinpath(@__DIR__, "..", "output", location, "carfree_analysis")
mkpath(output_dir)

@info "Car-free analysis starting" location=location stage1_steps=steps_s1 stage2_steps=steps_s2

# ── Parameter sweep definitions ──────────────────────────────────────────────
# Each parameter: name, field to modify, values to sweep, default value

struct SweepParam
    name::String
    values::Vector{Float64}
    default::Float64
end

# Build sweep params from YAML or use hardcoded defaults
if haskey(_scenario, "sweep_params")
    sweep_params = [
        SweepParam(
            p["field"],
            Float64.(p["values"]),
            Float64(p["default"]),
        )
        for p in _scenario["sweep_params"]
    ]
else
    # Default: the 6 key policy levers for car-free transition
    sweep_params = [
        SweepParam("bus_budget",       [100_000, 200_000, 400_000, 800_000, 1_500_000], 100_000),
        SweepParam("car_parking_min",  [5.0, 10.0, 15.0, 20.0, 30.0],                  5.0),
        SweepParam("car_cost_per_km",  [1.15, 2.0, 3.0, 5.0, 8.0],                     1.15),
        SweepParam("bus_cost_per_trip", [2.50, 1.50, 0.50, 0.0, -1.0],                  2.50),
        SweepParam("cycle_preference", [0.3, 0.5, 0.7, 0.85, 0.95],                     0.3),
        SweepParam("bus_f_max_peak",   [6.0, 10.0, 15.0, 20.0, 30.0],                   6.0),
    ]
end

# ── Helper: run a single scenario and extract metrics ────────────────────────

function _run_scenario(params::Dict{String, Float64}, location::String,
                       steps::Int, seed::Int; collect_timeseries::Bool=false)
    cfg = load_config(location)

    # Apply parameter overrides
    for (k, v) in params
        if k == "bus_budget"
            cfg.bus_budget = v
        elseif k == "car_parking_min"
            cfg.car_parking_min = v
        elseif k == "car_cost_per_km"
            cfg.car_cost_per_km = v
        elseif k == "bus_cost_per_trip"
            # Negative = subsidy/incentive (stored as-is, mode choice handles it)
            cfg.bus_cost_per_trip = v
        elseif k == "cycle_preference"
            cfg.cycle_preference = v
        elseif k == "bus_f_max_peak"
            cfg.bus_f_max_peak = v
        end
    end

    model = initialize_model(; seed=seed, cfg=cfg)

    for _ in 1:steps
        Agents.step!(model, 1)
    end

    h = model.metrics_history
    pop = h[:population][end]

    # Mode counts
    n_car = h[:mode_car][end]
    n_bus = h[:mode_bus][end]
    n_walk = h[:mode_walk][end]
    n_cycle = h[:mode_cycle][end]
    n_train = h[:mode_train][end]
    non_car = n_bus + n_walk + n_cycle + n_train

    result = Dict{String, Any}(
        "params" => params,
        "steps" => steps,
        "population" => pop,
        "car_share" => pop > 0 ? n_car / pop * 100.0 : 100.0,
        "bus_share" => pop > 0 ? n_bus / pop * 100.0 : 0.0,
        "walk_share" => pop > 0 ? n_walk / pop * 100.0 : 0.0,
        "cycle_share" => pop > 0 ? n_cycle / pop * 100.0 : 0.0,
        "train_share" => pop > 0 ? n_train / pop * 100.0 : 0.0,
        "non_car_share" => pop > 0 ? non_car / pop * 100.0 : 0.0,
        "avg_satisfaction" => h[:avg_satisfaction][end],
        "energy_per_capita" => h[:energy_per_capita][end],
        "avg_commute" => h[:avg_commute][end],
    )

    if collect_timeseries
        result["ts_car"] = h[:mode_car] ./ max.(h[:population], 1.0) .* 100.0
        result["ts_bus"] = h[:mode_bus] ./ max.(h[:population], 1.0) .* 100.0
        result["ts_walk"] = h[:mode_walk] ./ max.(h[:population], 1.0) .* 100.0
        result["ts_cycle"] = h[:mode_cycle] ./ max.(h[:population], 1.0) .* 100.0
        result["ts_train"] = h[:mode_train] ./ max.(h[:population], 1.0) .* 100.0
        result["ts_energy"] = copy(h[:energy_per_capita])
        result["ts_satisfaction"] = copy(h[:avg_satisfaction])
        result["ts_stability"] = copy(h[:mode_stability])
    end

    return result
end

# ══════════════════════════════════════════════════════════════════════════════
# STAGE 1: Broad sweep — one parameter at a time, others at default
# ══════════════════════════════════════════════════════════════════════════════

@info "═══ STAGE 1: Broad sweep ($(length(sweep_params) * 5) runs, $(steps_s1) steps each) ═══"

# Build default parameter set
defaults = Dict{String, Float64}(p.name => p.default for p in sweep_params)

# Run baseline (all defaults)
@info "Running baseline"
baseline = _run_scenario(defaults, location, steps_s1, seed)
baseline_non_car = baseline["non_car_share"]
@info "Baseline complete" non_car=round(baseline_non_car, digits=1)

# Sweep each parameter independently
stage1_results = Dict{String, Vector{Dict{String, Any}}}()
marginal_impacts = Dict{String, Float64}()

for param in sweep_params
    @info "Sweeping $(param.name)" values=param.values
    param_results = Dict{String, Any}[]

    for val in param.values
        params = copy(defaults)
        params[param.name] = val
        r = _run_scenario(params, location, steps_s1, seed)
        push!(param_results, r)
        @info "  $(param.name)=$(val)" non_car=round(r["non_car_share"], digits=1)
    end

    stage1_results[param.name] = param_results

    # Marginal impact: max non-car share improvement over baseline
    best = maximum(r["non_car_share"] for r in param_results)
    marginal_impacts[param.name] = best - baseline_non_car
end

# Rank parameters by marginal impact
sorted_params = sort(collect(marginal_impacts), by=x -> -x[2])
@info "Parameter sensitivity ranking:"
for (i, (name, impact)) in enumerate(sorted_params)
    @info "  $(i). $(name): +$(round(impact, digits=1))% non-car share"
end

# ══════════════════════════════════════════════════════════════════════════════
# STAGE 2: Deep runs — best combos + policy packages
# ══════════════════════════════════════════════════════════════════════════════

@info "═══ STAGE 2: Deep runs ($(steps_s2) steps each) ═══"

# Build top 10 combos from Stage 1:
# For each parameter, find the best value, then combine top N parameters
top_param_names = [name for (name, _) in sorted_params]
top_param_values = Dict{String, Float64}()
for name in top_param_names
    results = stage1_results[name]
    best_result = results[argmax([r["non_car_share"] for r in results])]
    top_param_values[name] = best_result["params"][name]
end

# Generate combos by progressively adding the next-best parameter
combos = Dict{String, Float64}[]
for n in 1:min(length(top_param_names), 6)
    combo = copy(defaults)
    for i in 1:n
        combo[top_param_names[i]] = top_param_values[top_param_names[i]]
    end
    push!(combos, combo)
end

# Add reversed combos (best parameters with lesser values of top-1 parameter)
if length(top_param_names) >= 2
    # Combo: top-2 + top-3 only (without top-1)
    combo_no_top1 = copy(defaults)
    combo_no_top1[top_param_names[2]] = top_param_values[top_param_names[2]]
    combo_no_top1[top_param_names[3]] = top_param_values[top_param_names[3]]
    push!(combos, combo_no_top1)
end

# Policy packages — named scenarios combining multiple interventions
if haskey(_scenario, "policy_packages")
    # Build from YAML: keys become title-cased labels, values become param dicts
    policy_packages = Dict{String, Dict{String, Float64}}()
    for (key, params) in _scenario["policy_packages"]
        label = replace(titlecase(replace(key, "_" => " ")), r"\s+" => " ")
        policy_packages[label] = Dict{String, Float64}(
            string(k) => Float64(v) for (k, v) in params
        )
    end
else
    policy_packages = Dict{String, Dict{String, Float64}}(
        "Moderate Green" => Dict(
            "bus_budget" => 200_000.0,
            "car_parking_min" => 15.0,
            "bus_cost_per_trip" => 0.0,
            "cycle_preference" => 0.5,
            "car_cost_per_km" => 1.15,
            "bus_f_max_peak" => 6.0,
        ),
        "Aggressive Green" => Dict(
            "bus_budget" => 400_000.0,
            "car_parking_min" => 20.0,
            "car_cost_per_km" => 3.0,
            "bus_cost_per_trip" => 0.0,
            "cycle_preference" => 0.7,
            "bus_f_max_peak" => 15.0,
        ),
        "Utopia" => Dict(
            "bus_budget" => 800_000.0,
            "car_parking_min" => 30.0,
            "car_cost_per_km" => 5.0,
            "bus_cost_per_trip" => -1.0,
            "cycle_preference" => 0.9,
            "bus_f_max_peak" => 30.0,
        ),
    )
end

# Run all deep scenarios
deep_results = Dict{String, Any}[]

# Top combos
for (i, combo) in enumerate(combos)
    label = "Top-$(i) combo"
    @info "Running $label"
    r = _run_scenario(combo, location, steps_s2, seed; collect_timeseries=true)
    r["label"] = label
    push!(deep_results, r)
    @info "  $label: non_car=$(round(r["non_car_share"], digits=1))%, energy=$(round(r["energy_per_capita"], digits=3))"
end

# Policy packages
for (name, params) in policy_packages
    @info "Running policy: $name"
    r = _run_scenario(params, location, steps_s2, seed; collect_timeseries=true)
    r["label"] = name
    push!(deep_results, r)
    @info "  $name: non_car=$(round(r["non_car_share"], digits=1))%, energy=$(round(r["energy_per_capita"], digits=3))"
end

# Baseline deep run for comparison
baseline_deep = _run_scenario(defaults, location, steps_s2, seed; collect_timeseries=true)
baseline_deep["label"] = "Baseline"
pushfirst!(deep_results, baseline_deep)

# ══════════════════════════════════════════════════════════════════════════════
# OUTPUT: Charts
# ══════════════════════════════════════════════════════════════════════════════

@info "Generating charts..."

# ── Chart 1: Tornado diagram ────────────────────────────────────────────────
# Marginal effect of each parameter on non-car share

fig1 = Figure(size = (1200, 800), fontsize = 14)
ax_tornado = Axis(fig1[1, 1],
    xlabel = "Change in non-car mode share (percentage points)",
    title = "Parameter Sensitivity — Marginal Impact on Car-Free Transition",
    yticks = (1:length(sorted_params), [p[1] for p in sorted_params]))

colors = [:dodgerblue, :green, :orange, :purple, :teal, :crimson]
for (i, (name, impact)) in enumerate(sorted_params)
    barplot!(ax_tornado, [i], [impact],
        direction = :x, color = colors[mod1(i, length(colors))],
        bar_labels = :values, label_formatter = x -> "$(round(x, digits=1))%")
end

save(joinpath(output_dir, "tornado.svg"), fig1)
save(joinpath(output_dir, "tornado.png"), fig1; px_per_unit = 2)

# ── Chart 2: Time-series — mode split evolution for deep runs ────────────────

fig2 = Figure(size = (1800, 1200), fontsize = 14)

# Select up to 6 most interesting scenarios for readability
# Always include: Baseline, best combo, Moderate Green, Aggressive Green, Utopia
plot_scenarios = deep_results[1:min(length(deep_results), 8)]

ax_ts = Axis(fig2[1, 1:2],
    xlabel = "Step", ylabel = "Non-Car Mode Share (%)",
    title = "Mode Split Evolution — Deep Runs ($(steps_s2) steps)")

line_colors = [:gray60, :dodgerblue, :green, :orange, :purple, :teal, :crimson, :gold]
for (i, r) in enumerate(plot_scenarios)
    ts_non_car = 100.0 .- r["ts_car"]
    lines!(ax_ts, 1:length(ts_non_car), ts_non_car,
        linewidth = i == 1 ? 3 : 2,
        linestyle = i == 1 ? :dash : :solid,
        color = line_colors[mod1(i, length(line_colors))],
        label = r["label"])
end
axislegend(ax_ts, position = :lt, nbanks = 2)

# Bottom panels: energy + satisfaction for same scenarios
ax_e = Axis(fig2[2, 1], xlabel = "Step", ylabel = "kWh/capita",
            title = "Energy per Capita")
ax_s = Axis(fig2[2, 2], xlabel = "Step", ylabel = "Satisfaction",
            title = "Average Satisfaction")

for (i, r) in enumerate(plot_scenarios)
    haskey(r, "ts_energy") || continue
    c = line_colors[mod1(i, length(line_colors))]
    ls = i == 1 ? :dash : :solid
    lines!(ax_e, 1:length(r["ts_energy"]), r["ts_energy"],
        linewidth = 2, linestyle = ls, color = c)
    lines!(ax_s, 1:length(r["ts_satisfaction"]), r["ts_satisfaction"],
        linewidth = 2, linestyle = ls, color = c)
end

save(joinpath(output_dir, "timeseries.svg"), fig2)
save(joinpath(output_dir, "timeseries.png"), fig2; px_per_unit = 2)

# ── Chart 3: 2D heatmap of top-2 parameters ─────────────────────────────────

if length(sorted_params) >= 2
    p1_name = sorted_params[1][1]
    p2_name = sorted_params[2][1]
    p1_param = first(p for p in sweep_params if p.name == p1_name)
    p2_param = first(p for p in sweep_params if p.name == p2_name)

    # Run 5×5 grid of combinations
    @info "Running 2D heatmap sweep: $(p1_name) × $(p2_name)"
    heatmap_data = zeros(length(p1_param.values), length(p2_param.values))

    for (i, v1) in enumerate(p1_param.values)
        for (j, v2) in enumerate(p2_param.values)
            params = copy(defaults)
            params[p1_name] = v1
            params[p2_name] = v2
            r = _run_scenario(params, location, steps_s1, seed)
            heatmap_data[i, j] = r["non_car_share"]
        end
    end

    fig3 = Figure(size = (900, 700), fontsize = 14)
    ax_hm = Axis(fig3[1, 1],
        xlabel = p2_name, ylabel = p1_name,
        title = "Non-Car Mode Share (%) — $(p1_name) vs $(p2_name)",
        xticks = (1:length(p2_param.values), string.(p2_param.values)),
        yticks = (1:length(p1_param.values), string.(p1_param.values)))

    hm = heatmap!(ax_hm, 1:length(p1_param.values), 1:length(p2_param.values),
        heatmap_data, colormap = :viridis)
    Colorbar(fig3[1, 2], hm, label = "Non-Car Share (%)")

    # Add value labels on cells
    for i in 1:size(heatmap_data, 1), j in 1:size(heatmap_data, 2)
        text!(ax_hm, i, j, text = "$(round(heatmap_data[i,j], digits=1))",
            align = (:center, :center), fontsize = 11,
            color = heatmap_data[i,j] > 50 ? :white : :black)
    end

    save(joinpath(output_dir, "heatmap_2d.svg"), fig3)
    save(joinpath(output_dir, "heatmap_2d.png"), fig3; px_per_unit = 2)
end

# ── Chart 4: Energy comparison bar chart ─────────────────────────────────────

fig4 = Figure(size = (1200, 600), fontsize = 14)
ax_bar = Axis(fig4[1, 1],
    xlabel = "Scenario", ylabel = "kWh per capita",
    title = "Transport Energy Intensity Comparison",
    xticks = (1:length(deep_results), [r["label"] for r in deep_results]),
    xticklabelrotation = π/6)

energies = Float64[r["energy_per_capita"] for r in deep_results]
barplot!(ax_bar, 1:length(deep_results), energies,
    color = [i == 1 ? :gray60 : :dodgerblue for i in 1:length(deep_results)])

save(joinpath(output_dir, "energy_comparison.svg"), fig4)
save(joinpath(output_dir, "energy_comparison.png"), fig4; px_per_unit = 2)

# ══════════════════════════════════════════════════════════════════════════════
# OUTPUT: JSON — full results for further analysis
# ══════════════════════════════════════════════════════════════════════════════

json_data = Dict(
    "location" => location,
    "seed" => seed,
    "stage1" => Dict(
        "steps" => steps_s1,
        "baseline" => baseline,
        "sensitivity_ranking" => sorted_params,
        "per_parameter" => stage1_results,
    ),
    "stage2" => Dict(
        "steps" => steps_s2,
        "results" => deep_results,
    ),
)

json_path = joinpath(output_dir, "carfree_analysis.json")
open(json_path, "w") do io
    JSON.print(io, json_data, 2)
end

# ══════════════════════════════════════════════════════════════════════════════
# OUTPUT: Markdown summary
# ══════════════════════════════════════════════════════════════════════════════

md_path = joinpath(output_dir, "carfree_analysis.md")
open(md_path, "w") do io
    println(io, "# Car-Free Analysis: $(location)")
    println(io)
    println(io, "**Goal**: Can a car-free rural society work? What policies enable it?")
    println(io)

    println(io, "## Stage 1: Parameter Sensitivity ($(steps_s1) steps, one-at-a-time)")
    println(io)
    println(io, "Baseline non-car share: **$(round(baseline_non_car, digits=1))%**")
    println(io)
    println(io, "### Sensitivity Ranking (marginal impact on non-car share)")
    println(io)
    println(io, "| Rank | Parameter | Max Impact (pp) |")
    println(io, "|------|-----------|----------------|")
    for (i, (name, impact)) in enumerate(sorted_params)
        println(io, "| $i | $name | +$(round(impact, digits=1)) |")
    end

    println(io)
    println(io, "## Stage 2: Deep Runs ($(steps_s2) steps)")
    println(io)
    println(io, "| Scenario | Non-Car (%) | Car (%) | Bus (%) | Cycle (%) | Walk (%) | Energy (kWh/cap) | Satisfaction |")
    println(io, "|----------|-----------|--------|---------|----------|---------|-----------------|-------------|")
    for r in deep_results
        println(io, "| $(r["label"]) | $(round(r["non_car_share"], digits=1)) | $(round(r["car_share"], digits=1)) | $(round(r["bus_share"], digits=1)) | $(round(r["cycle_share"], digits=1)) | $(round(r["walk_share"], digits=1)) | $(round(r["energy_per_capita"], digits=3)) | $(round(r["avg_satisfaction"], digits=3)) |")
    end

    println(io)
    println(io, "## Policy Package Comparison")
    println(io)
    for (name, params) in policy_packages
        println(io, "### $name")
        r = first(r for r in deep_results if r["label"] == name)
        println(io, "- Non-car share: **$(round(r["non_car_share"], digits=1))%**")
        println(io, "- Energy: $(round(r["energy_per_capita"], digits=3)) kWh/capita")
        println(io, "- Satisfaction: $(round(r["avg_satisfaction"], digits=3))")
        println(io, "- Key parameters:")
        for (k, v) in params
            def = defaults[k]
            change = v == def ? "(unchanged)" : "(default: $def)"
            println(io, "  - $k = $v $change")
        end
        println(io)
    end

    # Conclusions
    best = deep_results[argmax([r["non_car_share"] for r in deep_results])]
    println(io, "## Key Findings")
    println(io)
    println(io, "1. **Most impactful parameter**: $(sorted_params[1][1]) (+$(round(sorted_params[1][2], digits=1)) pp)")
    if length(sorted_params) >= 2
        println(io, "2. **Second most impactful**: $(sorted_params[2][1]) (+$(round(sorted_params[2][2], digits=1)) pp)")
    end
    println(io, "3. **Best scenario**: $(best["label"]) — $(round(best["non_car_share"], digits=1))% non-car share")
    println(io, "4. **Baseline**: $(round(baseline_non_car, digits=1))% non-car share → car dominance of $(round(100 - baseline_non_car, digits=1))%")

    if best["non_car_share"] > 50.0
        println(io, "5. **Car-free majority is achievable** with the right policy combination")
    else
        println(io, "5. **Car-free majority not achieved** — maximum non-car share: $(round(best["non_car_share"], digits=1))%")
    end
end

@info "Car-free analysis complete" output_dir=output_dir
println("\nResults: $output_dir")
println("  - carfree_analysis.json (full data)")
println("  - carfree_analysis.md (summary)")
println("  - tornado.svg/png (sensitivity)")
println("  - timeseries.svg/png (mode evolution)")
println("  - heatmap_2d.svg/png (2D sweep)")
println("  - energy_comparison.svg/png (energy)")
