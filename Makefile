.PHONY: run compare deps test clean headless export

# Launch interactive dashboard with GLMakie
run:
	mise exec -- julia --project=. scripts/run_simulation.jl

# Run policy comparison (low vs high transit budget)
compare:
	mise exec -- julia --project=. scripts/run_policy_compare.jl

# Run 20 steps headless and print metrics
headless:
	mise exec -- julia --project=. -e '\
		using UrbanGrowth, Agents; \
		model = initialize_model(); \
		for i in 1:20; Agents.step!(model, 1); end; \
		h = model.metrics_history; \
		println("Population: ", Int(h[:population][end])); \
		println("Avg commute: ", round(h[:avg_commute][end], digits=1), " min"); \
		println("Satisfaction: ", round(h[:avg_satisfaction][end], digits=3)); \
		println("Bus routes: ", Int(h[:bus_routes_active][end])); \
		println("Sprawl index: ", round(h[:sprawl_index][end], digits=3))'

# Install/update dependencies
deps:
	mise exec -- julia --project=. -e 'using Pkg; Pkg.instantiate()'

# Run tests
test:
	mise exec -- julia --project=. test/runtests.jl

# Export simulation results (SVG maps, charts, JSON, report)
# Usage: STEPS=100 SEED=42 make export
export:
	mise exec -- julia --project=. scripts/run_export.jl

# Remove cached data and manifest
clean:
	rm -rf data/ Manifest.toml
