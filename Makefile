.PHONY: run deps test clean

deps:
	mise exec -- julia --project=. -e 'using Pkg; Pkg.instantiate()'

run:
	mise exec -- julia --project=. scripts/run_simulation.jl

test:
	mise exec -- julia --project=. test/runtests.jl

clean:
	rm -rf data/ Manifest.toml
