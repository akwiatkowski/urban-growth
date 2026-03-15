# Urban Growth ABM

An agent-based model of urban and suburban growth for small Polish towns, built in Julia. The simulation places residents and businesses on real OpenStreetMap road networks, models commute patterns across five transport modes, auto-optimizes bus routes under a budget constraint, and tracks land use change, sprawl, energy consumption, and resident satisfaction over a 20-year horizon.

This is a research and learning project — an exercise in Julia, agent-based modeling, GPU computing, and urban planning economics. It is not production software.

<p align="center">
  <img src="docs/assets/boguszow-gorce-growth.gif" alt="Boguszów-Gorce — population growth and bus route evolution over 20 years" width="700">
  <br>
  <em>Boguszów-Gorce (Lower Silesia) — population density and bus route evolution over 20 simulated years</em>
</p>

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
- **Commercial construction** — population clusters lacking local shops trigger automatic commercial building. Three tiers: village sklep spożywczy (5 jobs), suburban mixed retail (15 jobs), center commercial (30 jobs). Detection uses cluster population, distance to nearest SHOP, and road access.
- **Municipal budget** — property tax and income tax revenue fund transit. Creates a virtuous cycle: transit investment → higher land values → more tax revenue → more transit budget. Calibrated to Polish gmina GUS 2022 data (Pobiedziska benchmark).
- **Agent demographics** — four household types (young professional, family, couple, retiree) with differentiated behavior: cycling willingness, relocation rates, satisfaction weights, and location preferences. Retirees cannot cycle; families value school proximity; young professionals relocate frequently.
- **Energy accounting** — per-mode energy intensity (kWh/passenger-km) from published sources, aggregated into total transport energy and per-capita intensity.
- **Congestion feedback** — BPR volume-delay functions on ring-based road capacity, so car commute times increase as traffic grows.
- **Land economics** — land values follow a hedonic model: base price x centrality premium x transit premium x agglomeration factor, with parameters cited from transport economics literature.

## How the Simulation Works

This section explains the simulation's internals — the loop structure, agent behavior, economic models, and feedback mechanisms. No code is shown, but links point to the relevant source files.

### The Simulation Loop

Each simulation step represents one quarter (3 months). The main loop in [`step_functions.jl`](src/simulation/step_functions.jl) executes these phases in order:

1. **Land dynamics** — evaluate every grid cell for land use transitions (farmland → residential, vacancy → shop, gentrification). Cells under development pressure from nearby population and road access convert their land mix. Declining areas revert to vacancy. See [`land_dynamics.jl`](src/world/land_dynamics.jl).

2. **Neighborhood statistics** — sweep the grid to compute per-cell metrics at radius-4 (~200m) and radius-6 (~300m): nearby population, green space fraction, and service fraction. These feed into satisfaction, settlement weights, and commercial demand detection. See [`neighborhood.jl`](src/world/neighborhood.jl).

3. **Land values** — update the hedonic price model: base price x centrality premium x transit access premium x agglomeration effect. GPU-accelerated on Apple Silicon via Metal.jl stencil kernels, with automatic CPU fallback. See [`economics.jl`](src/world/economics.jl) and [`gpu_grid.jl`](src/world/gpu_grid.jl).

4. **Agent decisions** — each resident agent evaluates their commute mode using a generalized cost model (time x value-of-time + monetary cost), computes satisfaction from a weighted utility function, and decides whether to relocate. Mode choice is household-type-aware: retirees cannot cycle, young professionals cycle at higher rates. See [`decisions.jl`](src/agents/decisions.jl) and [`resident.jl`](src/agents/resident.jl).

5. **Congestion** — BPR volume-delay functions update car travel times based on traffic volume in concentric rings. More car commuters → slower car trips → some agents switch to transit. See [`congestion.jl`](src/world/congestion.jl).

6. **Transit optimization** — every few steps (gated by mode stability > 60%), the bus route optimizer runs a two-phase MILP: first bootstrap the best non-overlapping route set from candidates, then evolve routes with mutations (add/move/remove stops, extend/truncate). Budget comes from the municipal revenue model or a per-capita formula. See [`bus_optimizer.jl`](src/transport/bus_optimizer.jl).

7. **Growth** — overcrowded cells spawn new young agents who settle via preference-weighted sampling. If no suitable cell has capacity, construction builds new buildings on farmland/vacant cells near existing settlements. Commercial construction triggers when population clusters lack local shops. See [`construction.jl`](src/world/construction.jl) and [`settlement.jl`](src/world/settlement.jl).

8. **Agent lifecycle** — young agents that have existed long enough promote to the mature pool. Periodic GC merging consolidates similar mature agents (same cell, similar income) to keep the agent count bounded. Under high pool pressure, merging escalates to neighborhood and global scope with ramping budgets. See [`lifecycle.jl`](src/agents/lifecycle.jl).

9. **Metrics collection** — 43+ quantities are recorded each step: population, mode split (5 modes), energy consumption, land use composition, satisfaction, ridership, demographics by household type, municipal revenue, and more. See [`collectors.jl`](src/simulation/collectors.jl).

### The Grid World

The simulation operates on a 50m x 50m grid overlaid on real OpenStreetMap geography. Each cell is a [`LandParcel`](src/types/land.jl) with:

- **Land mix** — a fractional composition across 6 land use types (FARMLAND, RESIDENTIAL, SHOP, WORK, PARK, VACANT) stored as an `NTuple{6, Float64}`. A cell can be 60% residential + 30% shop + 10% park. This captures mixed-use reality better than discrete categories.
- **Population and capacity** — how many people live here vs. how many can (derived from OSM building area at 35 m2/person, GUS 2021 standard).
- **Building stock** — count and total area of buildings, used for capacity computation and construction decisions.
- **Precomputed spatial fields** — distance to center, school proximity, train station access, nearest road node. Computed once at initialization from OSM data. See [`precompute.jl`](src/world/precompute.jl).
- **Economic state** — land value (PLN/m2) from the hedonic model, development pressure from a GPU-computed stencil.

The grid is initialized from real OSM data: building footprints determine initial land use fractions, POIs (parks, shops, schools, churches) enrich the land mix, and the road network provides graph connectivity. See [`building_loader.jl`](src/world/building_loader.jl) and [`osm_poi_loader.jl`](src/world/osm_poi_loader.jl).

### Agents and Demographics

Residents are agent structs managed by [Agents.jl](https://github.com/JuliaDynamics/Agents.jl) on an OSM graph space. Each agent represents a household (via a `weight` field — one agent can represent 5 or 50 people) and carries:

- **Home and work zones** — grid cell coordinates for residence and employment.
- **Commute mode** — one of `:walk`, `:cycle`, `:bus`, `:train`, `:car`, chosen each step by generalized cost minimization.
- **Household type** — `:young_professional`, `:family`, `:couple`, or `:retiree`, assigned at creation with configurable distribution. Type affects cycling willingness, relocation rate, satisfaction weights, and location preference. See [`model_init.jl`](src/simulation/model_init.jl) for assignment logic.
- **Maturity** — `:young` (recently settled, may be evicted by merging) or `:mature` (established). Young agents promote after a configurable number of steps.
- **Satisfaction** — a weighted utility combining commute time, service access, green space, transit quality, density comfort, and (for families) school proximity. Retirees get a walkability bonus. Low satisfaction increases relocation probability.

Work assignment uses a gravity model: agents are more likely to work at closer, larger employment centers. External cities (e.g., Poznan for Pobiedziska residents) are reachable by train for agents near stations.

### Transport Economics

Mode choice follows the generalized cost framework from transport economics. For each feasible mode, the agent computes:

**Generalized cost = Value of Time x travel time + monetary cost + comfort adjustments**

Key parameters (all configurable, all cited in [`config.jl`](src/types/config.jl)):
- Value of travel time: 34.38 PLN/hr (Polish Ministry of Infrastructure 2018)
- Transit in-vehicle time valued at 85% of car driving time (passengers can read/rest — Litman 2023, Wardman et al. 2016)
- Car cost: 1.15 PLN/km total (fuel + depreciation + insurance + parking)
- Bus cost: 2.50 PLN/trip (monthly pass amortized)
- Cycling cost: 0.02 PLN/km (e-bike electricity only)

The agent picks the cheapest feasible mode. Walking is free but limited to ~15 minutes. Cycling depends on household type (0-60% willingness). Bus requires a nearby stop with adequate frequency. Train requires station proximity and an external city connection.

### Bus Route Optimization

The transit system is optimized using mixed-integer linear programming (JuMP + HiGHS solver). The optimizer runs in two phases:

1. **Bootstrap** — generate candidate routes using three heuristics (radial from center, loop through high-population areas, feeder connecting clusters to trunk routes), then select the best non-overlapping set via MILP. See [`bus_heuristic.jl`](src/transport/bus_heuristic.jl).

2. **Evolution** — make small mutations (add/move/remove stops, extend/truncate routes) and accept changes that improve system-wide ridership without exceeding budget. Peak and off-peak frequencies are optimized per route.

**Growth corridors** are policy-driven routes connecting growing villages to the town center or train station. They get a reserved budget share (25%) and are protected from profit-driven removal — a public service commitment. When a corridor achieves sufficient ridership, it graduates to a regular route. See the corridor system in [`bus_optimizer.jl`](src/transport/bus_optimizer.jl).

Stop catchment uses network-based walking sheds (Dijkstra isochrones on the pedestrian graph) rather than Euclidean circles, giving realistic coverage in areas with barriers like rivers or railways. See [`walking_shed.jl`](src/transport/walking_shed.jl).

### Municipal Economics

Two funding models are available (selected via config):

1. **Simple formula** (default): `budget = base + per_capita x population + per_passenger x ridership`
2. **Municipal budget loop** (opt-in): property tax and income tax revenue flow through a municipal budget, with a configurable fraction allocated to transit. This creates a feedback loop: better transit → higher land values → more property tax → bigger transit budget. Calibrated to Polish gmina data (GUS 2022, Pobiedziska ~20k pop benchmark). See [`municipal_budget.jl`](src/world/municipal_budget.jl).

### Land Use Feedback Loops

The simulation captures several reinforcing and balancing loops:

- **Transit-land value loop** — bus stops increase nearby transit scores → land values rise → more property tax → bigger transit budget → more/better routes.
- **Agglomeration** — population clusters attract shops (commercial construction) → more jobs + services → higher satisfaction → more residents settle nearby.
- **Sprawl-congestion loop** — suburban growth lengthens car commutes → congestion worsens → generalized cost tips toward transit → demand for transit increases.
- **Growth corridor feedback** — villages growing beyond transit reach get corridor routes → transit access improves → settlement weights increase → more growth, reinforcing the corridor's ridership case.
- **Density comfort** — overcrowding reduces satisfaction → residents relocate outward → pressure distributes. Parks soften crowding discomfort (McCord et al. 2014).

### GPU Acceleration

The two heaviest per-step grid operations run on Apple Silicon GPUs via [Metal.jl](https://github.com/JuliaGPU/Metal.jl) and KernelAbstractions.jl:

- **Land value stencil** — computes neighborhood population sums and land use fractions in a single pass over a 13x13 window per cell.
- **Development pressure** — evaluates transition potential across the full grid.

Both kernels operate on pre-allocated `MtlMatrix{Float32}` buffers with a single upload/compute/download cycle per step. Results are within <5% of Float64 CPU computation (verified by tests). The system detects GPU availability at startup and falls back to CPU automatically. See [`gpu_grid.jl`](src/world/gpu_grid.jl).

### Data Sources and Calibration

All model parameters are cited in [`config.jl`](src/types/config.jl) with sources. Key references:

- **Housing density**: GUS 2021 (35 m2/person Polish average)
- **Transport costs**: Polish Ministry of Infrastructure 2018, GDDKiA 2022, Koleje Wielkopolskie 2024 tariffs
- **Value of time**: Klos-Adamkiewicz 2021 (Polish VOT study)
- **Transit perception**: Litman 2023 (VTPI), Wardman et al. 2016 (UK national IVT study)
- **Congestion**: BPR 1964, HCM 2016 (volume-delay functions)
- **Municipal finance**: GUS 2022 gmina revenue data (Pobiedziska benchmark)
- **Park-density effect**: McCord et al. 2014 (parks mitigate crowding discomfort)
- **Road network, buildings, POIs**: OpenStreetMap via Overpass API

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

# Run tests (~59k assertions)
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
│   │   ├── neighborhood.jl    #   Per-step neighborhood statistics
│   │   ├── construction.jl    #   Dynamic building construction (residential + commercial)
│   │   └── municipal_budget.jl#   Property tax revenue → transit budget loop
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
│   │   └── collectors.jl      #   Metrics collection (43+ tracked quantities)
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
│   └── runtests.jl            # ~59,000 assertions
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
