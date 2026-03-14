.PHONY: sim dashboard compare sweep carfree test deps clean format lint

# ── Simulation targets ───────────────────────────────────────────────────────
# All targets accept CONFIG=<path> for scenario YAML, or legacy ENV vars.
# Example: make sim CONFIG=config/export/pobiedziska-baseline.yml
#          LOCATION=strzelno make sim

# Run simulation export (headless, CairoMakie → SVG/PNG/JSON)
sim:
	mise exec -- julia --project=. scripts/run_export.jl $(CONFIG)

# Budget sensitivity sweep
sweep:
	mise exec -- julia --project=. scripts/run_budget_sweep.jl $(CONFIG)

# Car-free society analysis
carfree:
	mise exec -- julia --project=. scripts/run_carfree_analysis.jl $(CONFIG)

# Interactive dashboard (GLMakie)
dashboard:
	mise exec -- julia --project=. scripts/run_simulation.jl $(CONFIG)

# Policy comparison (GLMakie)
compare:
	mise exec -- julia --project=. scripts/run_policy_compare.jl $(CONFIG)

# ── Utility ──────────────────────────────────────────────────────────────────

test:
	mise exec -- julia --project=. test/runtests.jl

deps:
	mise exec -- julia --project=. -e 'using Pkg; Pkg.instantiate()'
	brew install typst

format:
	mise exec -- julia --project=. -e 'using JuliaFormatter; format("src/"); format("test/"); format("scripts/")'

lint:
	mise exec -- julia --project=. scripts/run_jet.jl

clean:
	rm -rf data/ Manifest.toml
