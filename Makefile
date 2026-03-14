.PHONY: run test deps clean format lint

# ── Unified runner ────────────────────────────────────────────────────────────
# Task is determined by the `task` field in the scenario YAML, or inferred
# from the config directory name (export/, sweep/, analysis/, dashboard/, compare/).
#
# Examples:
#   make run CONFIG=config/export/pobiedziska-baseline.yml
#   make run CONFIG=config/sweep/pobiedziska-enhanced.yml
#   make run CONFIG=config/dashboard/pobiedziska.yml
#   LOCATION=strzelno make run                             # legacy ENV → export

run:
	mise exec -- julia --project=. scripts/run.jl $(CONFIG)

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
