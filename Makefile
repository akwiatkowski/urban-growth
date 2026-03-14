.PHONY: run compare deps test clean headless export format format-check lint lint-quick sweep budget-analysis carfree-analysis

# Launch interactive dashboard with GLMakie (default: pobiedziska)
run:
	mise exec -- julia --project=. scripts/run_simulation.jl

# Run policy comparison (low vs high transit budget)
compare:
	mise exec -- julia --project=. scripts/run_policy_compare.jl

# Run 20 steps headless and print metrics (default: pobiedziska)
headless:
	mise exec -- julia --project=. -e '\
		using UrbanGrowth, Agents; \
		location = get(ENV, "LOCATION", "pobiedziska"); \
		model = initialize_model(; location=location); \
		for i in 1:20; Agents.step!(model, 1); end; \
		h = model.metrics_history; \
		println("Location: ", model.config.location_name); \
		println("Population: ", round(Int, h[:population][end])); \
		println("Avg commute: ", round(h[:avg_commute][end], digits=1), " min"); \
		println("Satisfaction: ", round(h[:avg_satisfaction][end], digits=3)); \
		println("Bus routes: ", round(Int, h[:bus_routes_active][end])); \
		println("Sprawl index: ", round(h[:sprawl_index][end], digits=3))'

# Install/update dependencies
deps:
	mise exec -- julia --project=. -e 'using Pkg; Pkg.instantiate()'
	brew install typst

# Run tests
test:
	mise exec -- julia --project=. test/runtests.jl

# Export simulation results (SVG+PNG maps, charts, JSON, report)
# Usage: LOCATION=strzelno STEPS=100 SEED=42 make export
export:
	mise exec -- julia --project=. scripts/run_export.jl

# Budget sensitivity sweep (Pareto frontier)
sweep:
	mise exec -- julia --project=. scripts/run_budget_sweep.jl

# Enhanced budget sweep (coarse + zoom around knee + stability panel)
budget-analysis:
	ENHANCED=1 mise exec -- julia --project=. scripts/run_budget_sweep.jl

# Car-free society analysis (2-stage: broad sweep + deep runs + policy packages)
carfree-analysis:
	mise exec -- julia --project=. scripts/run_carfree_analysis.jl

# ── Code quality ──────────────────────────────────────────────────────────────

# Format all Julia source files in-place (src/, test/, scripts/)
format:
	mise exec -- julia --project=. -e '\
		using JuliaFormatter; \
		format("src/"); \
		format("test/"); \
		format("scripts/")'

# Check formatting without modifying files (CI-friendly, exit 1 if unformatted)
format-check:
	mise exec -- julia --project=. -e '\
		using JuliaFormatter; \
		ok = format("src/", overwrite=false) && \
		     format("test/", overwrite=false) && \
		     format("scripts/", overwrite=false); \
		ok || exit(1); \
		println("✓ All files formatted")'

# Static analysis with JET.jl (full: errors + type stability)
lint:
	mise exec -- julia --project=. scripts/run_jet.jl

# Quick lint: type stability only (faster, skips error analysis)
lint-quick:
	mise exec -- julia --project=. scripts/run_jet.jl quick

# Remove cached data and manifest
clean:
	rm -rf data/ Manifest.toml

# ── Per-location targets ─────────────────────────────────────────────────────
# Usage: make strzelno-run, make wagrowiec-export, make elk-long-export, make gorowo-ilawieckie-headless

%-run:
	LOCATION=$* mise exec -- julia --project=. scripts/run_simulation.jl

%-long-export:
	LOCATION=$* STEPS=400 mise exec -- julia --project=. scripts/run_export.jl

%-frames:
	LOCATION=$* FRAMES=1 STEPS=80 mise exec -- julia --project=. scripts/run_export.jl

%-export:
	LOCATION=$* mise exec -- julia --project=. scripts/run_export.jl

%-headless:
	LOCATION=$* mise exec -- julia --project=. -e '\
		using UrbanGrowth, Agents; \
		location = get(ENV, "LOCATION", "pobiedziska"); \
		model = initialize_model(; location=location); \
		for i in 1:20; Agents.step!(model, 1); end; \
		h = model.metrics_history; \
		println("Location: ", model.config.location_name); \
		println("Population: ", round(Int, h[:population][end])); \
		println("Avg commute: ", round(h[:avg_commute][end], digits=1), " min"); \
		println("Satisfaction: ", round(h[:avg_satisfaction][end], digits=3)); \
		println("Bus routes: ", round(Int, h[:bus_routes_active][end])); \
		println("Sprawl index: ", round(h[:sprawl_index][end], digits=3))'
