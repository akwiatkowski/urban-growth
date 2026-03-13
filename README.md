# UrbanGrowth.jl

Agent-based model of urban growth for Polish towns. Simulates population movement,
land development, and auto-optimizing bus routes on real OpenStreetMap road network data.

## Features

- **Real-world OSM data**: drive/walk networks, building footprints, POIs, geographic features from Overpass API
- **Rich map rendering**: forests, water bodies, railways, admin boundaries, schools, churches, train stations — 3-layer rendering (background/midground/foreground)
- **Mixed-use land model**: fractional `LandMix` per grid cell (50m resolution, ~200x200 grid)
- **5 transport modes**: walk, cycle (e-bike), bus, train (regional rail), car — with mode choice hierarchy
- **Agent behaviors**: gravity-weighted OD commute, satisfaction-driven relocation, school proximity preference
- **Bus route optimization**: loop routes on real roads via JuMP/HiGHS MILP, auto-named stops & routes from landmarks
- **Inter-city commuting**: external employment centers (Poznań, Bydgoszcz, etc.) via regional train connections
- **Energy & emissions model**: per-mode kWh tracking (scientifically cited), CO₂ equivalent (Polish grid factor)
- **GPU acceleration**: Metal.jl kernels for land value & development pressure on Apple Silicon
- **Multi-location**: YAML config files for any Polish town (`config/<location>.yml`)
- **Interactive dashboard**: GLMakie with land use overlay, geographic features, agent scatter, bus routes, stop inspector
- **Headless export**: CairoMakie SVG+PNG maps, charts, JSON data, Markdown+PDF report

## Available Locations

| Location | Config Key | Coordinates |
|----------|-----------|-------------|
| Pobiedziska | `pobiedziska` | 52.4747N, 17.2872E |
| Strzelno | `strzelno` | 52.6276N, 18.1712E |
| Wagrowiec | `wagrowiec` | 52.8094N, 17.2025E |
| Gorowo Ilawieckie | `gorowo-ilawieckie` | 54.2844N, 20.4941E |

## Quick Start

```bash
# Install dependencies
make deps

# Run interactive dashboard (default: Pobiedziska)
make run

# Run for a different location
make strzelno-run
make wagrowiec-run
make gorowo-ilawieckie-run

# Or use LOCATION env var
LOCATION=strzelno make run
```

## Export

```bash
# Export SVG+PNG maps, charts, JSON, and Markdown report
make export
LOCATION=strzelno STEPS=100 SEED=42 BUS_BUDGET=150000 make export

# Per-location shorthand
make strzelno-export
make wagrowiec-export
```

Output goes to `output/<location_key>/<timestamp>-<step>/` with:
- SVG + PNG maps: transport, population density, land value, accessibility, stop catchment
- SVG + PNG charts: population, commute, satisfaction, sprawl, ridership, mode split, land use, energy
- `simulation_data.json`: structured metrics, transit system, per-stop analysis, ring analysis
- `report.md` + `report.pdf`: summary tables, energy analysis, CO₂ estimates, linked charts

## Other Commands

```bash
# Headless 20-step run with KPI printout
make headless
make strzelno-headless

# Policy comparison (low vs high transit budget)
make compare

# Run tests
make test

# Clean cached data
make clean
```

## Adding a New Location

1. Create `config/<key>.yml`:
   ```yaml
   name: Town Name
   center_lat: 52.1234
   center_lon: 17.5678
   area_size_km: 10
   external_cities:        # optional: regional commute destinations
     - name: Big City
       population: 500000
       jobs: 250000
       train_time_min: 30  # null (~) if no train
       car_time_min: 35
   ```

2. Run: `LOCATION=<key> make run`

The first run downloads and caches OSM data to `data/<key>*.json`.

## Project Structure

```
config/             YAML location configs (with external_cities for inter-city commuting)
src/
  UrbanGrowth.jl    Main module
  types/            SimConfig, LandUse/LandMix, Resident/Business, TransitSystem, MapFeatures
  world/            OSM loading, buildings, POIs, geographic features, zone grid, economics, GPU
  agents/           Mode choice (walk/cycle/bus/train/car), resident behavior, business behavior
  transport/        OD matrix, bus route heuristic + MILP optimizer, route analysis
  simulation/       Collectors (incl. energy tracking), step functions, model initialization
  visualization/    GLMakie map, geo features renderer, overlays, bus routes, metrics panel
  export/           CairoMakie SVG+PNG maps, charts (8 types), JSON, Markdown+PDF report
scripts/
  run_simulation.jl Interactive dashboard entry point
  run_export.jl     Headless export entry point
  run_policy_compare.jl  Budget comparison
test/
  runtests.jl       45,900+ assertions
```

## Dependencies

Julia 1.10+, key packages: Agents.jl, LightOSM, Graphs.jl, GLMakie, CairoMakie,
JuMP + HiGHS, Metal.jl, KernelAbstractions, NearestNeighbors, YAML.

For PDF report export: `pandoc` + `typst` (`brew install typst`).

## License

GPLv3
