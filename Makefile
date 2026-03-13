.PHONY: run compare deps test clean headless export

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
		println("Population: ", Int(h[:population][end])); \
		println("Avg commute: ", round(h[:avg_commute][end], digits=1), " min"); \
		println("Satisfaction: ", round(h[:avg_satisfaction][end], digits=3)); \
		println("Bus routes: ", Int(h[:bus_routes_active][end])); \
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

# Remove cached data and manifest
clean:
	rm -rf data/ Manifest.toml

# ── Per-location targets ─────────────────────────────────────────────────────
# Usage: make strzelno-run, make wagrowiec-export, make gorowo-ilawieckie-headless

%-run:
	LOCATION=$* mise exec -- julia --project=. scripts/run_simulation.jl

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
		println("Population: ", Int(h[:population][end])); \
		println("Avg commute: ", round(h[:avg_commute][end], digits=1), " min"); \
		println("Satisfaction: ", round(h[:avg_satisfaction][end], digits=3)); \
		println("Bus routes: ", Int(h[:bus_routes_active][end])); \
		println("Sprawl index: ", round(h[:sprawl_index][end], digits=3))'
