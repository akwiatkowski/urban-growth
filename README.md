# Urban Growth ABM

An agent-based model of urban and suburban growth for small Polish towns, built in Julia. The simulation places residents and businesses on real OpenStreetMap road networks, models commute patterns across five transport modes, auto-optimizes bus routes under a budget constraint, and tracks land use change, sprawl, energy consumption, and resident satisfaction over a 20-year horizon.

This is a research and learning project — an exercise in Julia, agent-based modeling, GPU computing, and urban planning economics. It is not production software.

## What It Simulates

Each simulation step represents one quarter (3 months). Over 80 steps (20 years), the model evolves:

- **Population dynamics** — residents arrive, relocate based on satisfaction, and choose homes via a gravity model weighted by jobs, distance, and amenities.
- **Settlement model** — new residents settle via softmax-weighted cell attractiveness (service proximity, transit quality, green access, centrality, road access, crowding penalty, price). Cell capacity derived from OSM building stock (GUS 2021: 35 m²/person). Parks soften crowding discomfort (McCord et al. 2014). Capacity grows organically on high-pressure cells.
- **Land use transitions** — farmland and vacant land convert to residential/commercial under development pressure (population density, road access, land value). Declining areas can revert to vacancy.
- **Five transport modes** — walking, cycling (e-bike), bus, regional train, and car. Agents choose the mode with the lowest *generalized cost* (time x value-of-time + monetary cost), calibrated from Polish transport economics data.
- **Organic growth** — two-pool agent lifecycle (young/mature) with dynamic construction. Overcrowding spawns young agents who settle via preference-weighted sampling (urban/suburban/village), construct new buildings on FARMLAND/VACANT cells near existing settlements, and eventually promote to mature. Periodic GC merging consolidates similar agents to bound agent count.
- **Bus route optimization** — a two-phase MILP optimizer (JuMP + HiGHS): bootstrap selects the best non-overlapping route set, then incremental evolution makes small mutations (add/move/remove stops, extend routes) evaluated against system-wide ridership. Peak/off-peak frequencies optimized under budget constraint. Four route types: radial, loop, feeder, and corridor.
- **Growth corridors** — policy-driven bus routes connecting growing villages to town center or train stations. 25% of budget reserved for corridors (max 2 at a time). Corridors graduate to regular routes at ridership threshold, with very conservative removal (public service commitment, not profit-driven).
- **Dynamic transit budget** — formula: `budget = base + per_capita x population + per_passenger x daily_ridership`, scaling investment with town growth. Enabled by default.
- **Mode stability gate** — route optimization only proceeds when agent mode choices have settled (>60% stable), preventing route thrashing. Post-optimization re-evaluation immediately updates boarding data.
- **Inter-city commuting** — residents near train stations can commute to external employment centers (e.g., Pobiedziska residents working in Poznan), with train times from real PKP/Koleje Wielkopolskie timetables.
- **Energy accounting** — per-mode energy intensity (kWh/passenger-km) from published sources, aggregated into total transport energy and per-capita intensity.
- **Congestion feedback** — BPR volume-delay functions on ring-based road capacity, so car commute times increase as traffic grows.
- **Land economics** — land values follow a hedonic model: base price x centrality premium x transit premium x agglomeration factor, with parameters cited from transport economics literature.

## Key Features

- **Real geography** — downloads and caches OSM road networks, buildings, POIs, water bodies, forests, railways, and administrative boundaries via the Overpass API. The 50m grid overlay derives initial land use from actual building footprints and tags.
- **GPU acceleration** — Metal.jl kernels on Apple Silicon for the two heaviest grid operations (land value stencil and development pressure), with automatic CPU fallback.
- **Interactive dashboard** — GLMakie window with the OSM map, color-coded land use overlay, agent positions, bus routes with perpendicular offsets on shared segments, clickable bus stops with ridership info, and KPI sidebar with sparklines.
- **Headless export** — CairoMakie pipeline producing SVG+PNG maps, trend charts, a structured JSON data dump, and a Markdown/PDF report with tables and references to charts.
- **Network-based walking sheds** — Dijkstra isochrones on the pedestrian graph replace Euclidean circles for bus stop catchment, giving realistic coverage in areas with barriers (rivers, railways).
- **Transfer modeling** — transit graph enables multi-route journeys with one transfer, making bus competitive for longer trips.
- **Budget sensitivity** — sweep across budget levels to find the Pareto-optimal transit investment, with optional enhanced mode zooming around the knee point.
- **Car-free analysis** — two-stage exploration: broad sweep of 6 policy levers (budget, parking cost, car cost, bus fare, cycling preference, frequency cap), then deep runs with named policy packages (Moderate Green, Aggressive Green, Utopia). Outputs tornado diagrams, time-series, 2D heatmaps, and energy comparisons.
- **Policy comparison** — run two scenarios side-by-side (e.g., low vs high transit budget) and compare trajectories.
- **Animation export** — per-step PNG frames stitched into MP4 video showing population and transport evolution.

## Available Locations

Location configuration files live in `locations/`. Each YAML specifies coordinates, map area, and external employment centers with train/car travel times:

| Location | Config Key | Region |
|---|---|---|
| Pobiedziska | `pobiedziska` | Wielkopolska (satellite of Poznan) |
| Strzelno | `strzelno` | Kujawy |
| Wagrowiec | `wagrowiec` | Wielkopolska |
| Gorowo Ilawieckie | `gorowo-ilawieckie` | Warmia |
| Elk | `elk` | Masuria |
| Szczecinek | `szczecinek` | West Pomerania |
| Boguszow-Gorce | `boguszow-gorce` | Lower Silesia |
| Jasliska | `jasliska` | Podkarpacie (Bieszczady) |
| Sepolno Krajenskie | `sepolno-krajenskie` | Kujawy-Pomerania |
| Bystrzyca Klodzka | `bystrzyca-klodzka` | Lower Silesia |

## Running

Requires Julia 1.10+ and [mise](https://mise.jdx.dev/) for version management. First install dependencies:

```bash
make deps
```

All simulation tasks use the unified runner with a scenario YAML config:

```bash
# Export maps, charts, JSON, and PDF report
make run CONFIG=config/export/pobiedziska-baseline.yml

# Interactive GLMakie dashboard
make run CONFIG=config/dashboard/pobiedziska.yml

# Budget sensitivity sweep (Pareto frontier)
make run CONFIG=config/sweep/pobiedziska-enhanced.yml

# Car-free society analysis (6-parameter sweep + policy packages)
make run CONFIG=config/analysis/pobiedziska-carfree.yml

# Animation export (per-step frames → MP4)
make run CONFIG=config/export/pobiedziska-frames.yml

# Legacy ENV-based fallback (defaults to export task)
LOCATION=strzelno make run

# Run tests (~66k assertions)
make test

# Format code (JuliaFormatter)
make format

# Static analysis (JET.jl — type stability + error detection)
make lint

# Clean cached data
make clean
```

The `task` field in each scenario YAML determines what runs (`export`, `dashboard`, `sweep`, `carfree`, `compare`). If omitted, the task is inferred from the config directory name.

## Adding a New Location

1. Create `locations/<key>.yml`:
   ```yaml
   name: Town Name
   center_lat: 52.1234
   center_lon: 17.5678
   area_size_km: 10
   external_cities:        # optional: regional commute destinations
     - name: Big City
       population: 500000
       jobs: 250000
       train_time_min: 30  # null (~) if no train connection
       car_time_min: 35
   ```

2. Create a scenario config in `config/export/<key>-baseline.yml`:
   ```yaml
   task: export
   location: <key>
   total_steps: 80
   seed: 42
   ```

3. Run: `make run CONFIG=config/export/<key>-baseline.yml`

The first run downloads and caches OSM data to `data/<key>*.json`.

## Output

Running `make export` produces a timestamped directory under `output/<location>/<timestamp>-<step>/`:

**Maps** (SVG + PNG):
- Transport network — bus routes, stops with daily passenger counts, classified roads
- Population density — Gaussian-smoothed heatmap
- Land value — hedonic model output (PLN/m2, log scale)
- Transit proximity — distance to nearest bus stop or train station
- Walking shed / stop catchment — network-based coverage overlaps
- Functional accessibility, satisfaction, energy intensity raster maps
- Land use change — what transitioned since step 0
- Transit network schematic (metro-map style)

**Charts** (SVG + PNG):
- Population, commute time, satisfaction, sprawl index trends
- Transit ridership, mode split (5 modes stacked area)
- Land use composition, energy composition
- Transit access histogram (population by distance to nearest stop)

**Data**:
- `simulation_data.json` — full structured dump (metadata, time series, transit system, stop metrics)
- `report.md` + `report.pdf` — summary with parameter tables, route performance, energy analysis, CO2 estimates

## Project Structure

```
urban-growth/
├── locations/                 # Per-town location YAML configs (coords, external cities)
├── config/                    # Scenario YAML configs (task, overrides)
│   ├── export/                #   Export tasks (maps, charts, reports, frames)
│   ├── sweep/                 #   Budget sensitivity sweeps
│   ├── analysis/              #   Car-free analysis
│   └── dashboard/             #   Interactive dashboard
├── scripts/
│   ├── run.jl                 # Unified runner — dispatches by scenario `task` field
│   ├── tasks/                 # Task implementations (included by run.jl)
│   │   ├── export.jl          #   Headless CairoMakie export pipeline
│   │   ├── sweep.jl           #   Budget sensitivity analysis
│   │   ├── carfree.jl         #   Car-free society analysis (2-stage sweep)
│   │   ├── dashboard.jl       #   Interactive GLMakie dashboard
│   │   └── compare.jl         #   Side-by-side budget comparison
│   └── run_jet.jl             # JET.jl static analysis
├── src/
│   ├── UrbanGrowth.jl         # Module definition and exports
│   ├── types/                 # Data structures
│   │   ├── config.jl          #   SimConfig with cited defaults
│   │   ├── land.jl            #   LandUse enum, LandMix, LandParcel, ZoneGrid
│   │   ├── agents.jl          #   Resident, Business (Agents.jl)
│   │   ├── transport.jl       #   BusStop, BusRoute, TransitSystem
│   │   └── map_features.jl    #   GeoPolygon, GeoLine, PointFeature, PlaceLabel
│   ├── world/                 # World building from OSM data
│   │   ├── osm_loader.jl      #   Download + cache OSM road networks
│   │   ├── building_loader.jl #   Parse buildings into grid land use fractions
│   │   ├── osm_poi_loader.jl  #   POIs via Overpass API
│   │   ├── feature_loader.jl  #   Geographic features (water, forests, railways)
│   │   ├── zone_grid.jl       #   50m grid overlay
│   │   ├── spatial_index.jl   #   KDTree for proximity queries
│   │   ├── economics.jl       #   Hedonic land value model
│   │   ├── gpu_grid.jl        #   Metal.jl GPU acceleration
│   │   ├── congestion.jl      #   BPR volume-delay model
│   │   ├── land_dynamics.jl   #   Land use transitions
│   │   ├── settlement.jl      #   Settlement model (capacity, weights, eligibility)
│   │   ├── road_classifier.jl #   Road hierarchy from OSM tags
│   │   ├── precompute.jl      #   Static spatial fields
│   │   └── neighborhood.jl    #   Per-step neighborhood statistics
│   │   └── construction.jl    #   Dynamic building construction
│   ├── agents/                # Agent behavior
│   │   ├── decisions.jl       #   Generalized cost mode choice
│   │   ├── resident.jl        #   Satisfaction, relocation, commute
│   │   ├── lifecycle.jl       #   Young/mature merge + promote
│   │   └── business.jl        #   Revenue, hiring
│   ├── transport/             # Transit system
│   │   ├── commute.jl         #   OD matrix from commute patterns
│   │   ├── walking_shed.jl    #   Network-based stop catchments (Dijkstra)
│   │   ├── bus_heuristic.jl   #   Candidate route generation (loop/feeder/radial)
│   │   ├── bus_optimizer.jl   #   Two-phase MILP optimizer + dynamic budget
│   │   ├── route_analysis.jl  #   Segment sharing, offsets, stop metrics
│   │   └── transit_graph.jl   #   Multi-route journey planning with transfers
│   ├── simulation/            # Simulation core
│   │   ├── model_init.jl      #   Full initialization pipeline
│   │   ├── step_functions.jl  #   Per-step agent and model updates
│   │   └── collectors.jl      #   Metrics collection (34 tracked quantities)
│   ├── visualization/         # GLMakie interactive rendering
│   │   ├── dashboard.jl       #   Main dashboard layout
│   │   ├── map_view.jl        #   OSM base map
│   │   ├── land_overlay.jl    #   RGBA land use blending
│   │   ├── bus_routes.jl      #   Route drawing with offsets
│   │   ├── geo_features.jl    #   Water/forest/railway rendering
│   │   ├── road_rendering.jl  #   Classified road network
│   │   ├── metrics_panel.jl   #   KPI sidebar with sparklines
│   │   └── stop_inspector.jl  #   Clickable stop info panel
│   └── export/                # Headless CairoMakie export
│       ├── export_all.jl      #   Orchestrator
│       ├── export_maps.jl     #   Transport, population, land value, accessibility
│       ├── export_new_maps.jl #   Energy, satisfaction, land use change
│       ├── export_charts.jl   #   9 time-series charts
│       ├── export_data.jl     #   JSON dump
│       ├── export_report.jl   #   Markdown + PDF report
│       ├── export_schematic.jl#   Transit network schematic
│       ├── export_frame.jl    #   Per-step animation frames
│       ├── base_layer.jl      #   Shared map base layer
│       └── raster_utils.jl    #   Gaussian smoothing utilities
├── test/
│   └── runtests.jl            # ~66,000 assertions
├── .JuliaFormatter.toml       # Code formatting config
├── Makefile
└── Project.toml
```

## Dependencies

Julia 1.10+. Key packages:

| Package | Purpose |
|---|---|
| [Agents.jl](https://github.com/JuliaDynamics/Agents.jl) | Agent-based modeling framework with OSM space |
| [LightOSM.jl](https://github.com/DeloitteDigitalAPAC/LightOSM.jl) | OpenStreetMap data loading and graph routing |
| [GLMakie.jl](https://github.com/MakieOrg/Makie.jl) | Interactive dashboard rendering |
| [CairoMakie.jl](https://github.com/MakieOrg/Makie.jl) | Headless SVG/PNG export |
| [JuMP.jl](https://github.com/jump-dev/JuMP.jl) + HiGHS | MILP bus route optimization |
| [Metal.jl](https://github.com/JuliaGPU/Metal.jl) | GPU acceleration on Apple Silicon |
| [JET.jl](https://github.com/aviatesk/JET.jl) | Static analysis (type stability, error detection) |
| [JuliaFormatter.jl](https://github.com/domluna/JuliaFormatter.jl) | Code formatting |

For PDF report export: `pandoc` + `typst` (`brew install typst`).

## License

GPLv3
