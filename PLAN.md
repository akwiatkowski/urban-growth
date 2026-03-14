<!-- Generated and maintained by Claude -->

# Urban Growth ABM v2 — Refactor Progress

## Phase 1: 50m Grid + Mixed Land Use + Rename Types
- [x] Rename enum: COMMERCIAL → SHOP, INDUSTRIAL → WORK
- [x] LandMix struct (NTuple{6, Float64}) with helpers: pure_mix, fraction, dominant_use, has_use
- [x] LandParcel: land_use field → land_mix field, added amenity_count, shop_count
- [x] Config: grid_cell_size_m 200 → 50
- [x] SUPER_ZONE_SIZE: 5 → 20 (keeps ~1km super-zones at 50m)
- [x] Zone grid: KDTree from NearestNeighbors.jl for assign_nearest_nodes!
- [x] Building loader: produce LandMix per cell (fractional), enhanced classify_building (amenity/shop/leisure tags)
- [x] Economics: weighted land use multiplier from LandMix fractions
- [x] Land dynamics: transitions update LandMix (80/20 blend), zone_penalty uses dominant_use
- [x] Resident: green/service access from fractional LandMix sums
- [x] Business: zone_bonus from fraction(mix, SHOP) — continuous, not binary
- [x] Model init: placement uses has_use() for fractional matching
- [x] Step functions: growth spawning uses has_use()
- [x] Collectors: sprawl/land counts use fractional data
- [x] UrbanGrowth.jl: updated exports (SHOP, WORK, LandMix, helpers)
- [x] Visualization: updated LAND_USE_COLORS, dashboard legend
- [x] Tests: all 87 pass, headless 5-step smoke test verified
- [x] Bus optimizer: transit score radius 3→10 cells (500m at 50m resolution)

## Phase 2: Enhanced OSM Data (Parks, Amenities, POIs)
- [x] New file: src/world/osm_poi_loader.jl (Overpass API download + caching)
- [x] POI struct, classify_poi, estimate_way_area helpers
- [x] Integrate POIs into grid (parks→PARK fraction, shops/amenities→SHOP)
- [x] Enhanced building classification (amenity/shop/leisure priority — done in Phase 1)
- [x] Include in module, add JSON + Downloads deps
- [x] Tests: 105 pass, smoke test verified (1427 POIs, 1040 cells enriched)

## Phase 3: Walk/Car/Bus Transport Realism
- [x] Walk network download (osm_loader.jl: download_walk_network)
- [x] Spatial index infrastructure (spatial_index.jl: KDTree for cells + drive nodes)
- [x] Graph-based commute distance (graph_distance_km via Dijkstra, with haversine fallback)
- [x] Cached commute km on Resident (recomputed only on relocation)
- [x] Bus commute time model (walk + wait + ride components)
- [x] Mode choice with real distances (walk < 15min, bus < 1.5× car)
- [x] Gravity OD model for work zone assignment
- [x] Model init: stores drive + walk graphs, spatial index as model properties
- [x] Tests: 112 pass, avg commute 3.2 km, realistic mode split

## Phase 4: Bus Routes on Real Roads with Loops
- [x] Loop route generation on drive graph (TSP heuristic anchor ordering, shortest-path segments)
- [x] Greedy stop placement for coverage (300m min spacing, intersection preference)
- [x] path_nodes populated from real roads (350–984 nodes per route)
- [x] Optimizer: real distance cost, population coverage (8 routes, 12–33 km each)
- [x] Visualization: draw path_nodes on roads (fallback to stop coords)
- [x] Fix: LightOSM weights are in km, not meters (route_distance_km + graph_distance_km)

## Phase 5: Dashboard — 85% Map
- [x] Layout: 85% map + 15% sidebar, fixed 45px control bar
- [x] Mixed-use RGBA color overlay from LandMix (weighted blend of land use colors)
- [x] Compact metrics sidebar (stacked KPIs + population/satisfaction sparkline)

## Phase 6: Metal.jl GPU Acceleration
- [x] GPUGridState struct with pre-allocated MtlMatrix buffers (sync CPU↔GPU)
- [x] KernelAbstractions stencil kernel for neighbor population sum
- [x] Land values on GPU (stencil + broadcast formula)
- [x] Dev pressure on GPU (broadcast with dominant-use masking)
- [x] Graceful CPU fallback (GPU_AVAILABLE flag, try-catch in step function)
- [x] GPU↔CPU result equivalence test (<5% relative tolerance for Float32 vs Float64)

## Phase 7: Performance Tuning + Integration
- [x] Pre-cached cell lists (residential_cells, work_cells — rebuilt on transitions)
- [x] Shortest path cache (cached_commute_km on Resident, recomputed only on relocation)
- [x] Integration test: headless 20-step run, metrics validation, bus route connectivity
- [x] All 45k+ tests pass, 20-step run completes in ~32s

## Phase 8A: Route Offsets + Stop Metrics + Mode Split
- [x] `src/transport/route_analysis.jl`: build_segment_sharing, compute_offset_routes, compute_stop_metrics, all_unique_stops
- [x] Mode split tracking (mode_car, mode_bus, mode_walk) in collectors.jl
- [x] New metrics_history keys in model_init.jl
- [x] Exports in UrbanGrowth.jl

## Phase 8B: Dashboard Enhancements
- [x] `src/visualization/stop_inspector.jl`: click handler + info panel
- [x] Bus routes drawn with perpendicular offsets on shared segments
- [x] "Run 100" button with re-entrancy guard
- [x] Stop info panel in sidebar row 4
- [x] Backend-agnostic vis files (land_overlay, bus_routes) for CairoMakie compatibility

## Phase 8C: CairoMakie Export — SVG Maps & Charts
- [x] CairoMakie 0.15 added to Project.toml (compatible with GLMakie 0.13/Makie 0.24)
- [x] `src/export/export_maps.jl`: transport, population, land_value, accessibility, stop_catchment SVGs
- [x] `src/export/export_charts.jl`: population, commute, satisfaction, sprawl, ridership, mode_split, land_use SVGs

## Phase 8D: JSON & Markdown Report
- [x] `src/export/export_data.jl`: full structured JSON with metadata, metrics, transit, stops, rings
- [x] `src/export/export_report.jl`: markdown report with tables, chart references, PDF via pandoc+typst
- [x] `src/export/export_all.jl`: orchestrator creating timestamped output dir

## Phase 8E: Headless Export Script + Makefile
- [x] `scripts/run_export.jl`: CairoMakie headless, ENV vars (STEPS, SEED, BUS_BUDGET)
- [x] Makefile `export` target: `STEPS=100 SEED=42 make export`
- [x] Output dir format: `YYYYMMDD_HHMMSS-000080`
- [x] `output/` added to .gitignore

## Phase 8F: Tests
- [x] Route offset: segment sharing, offset coordinates for active routes
- [x] Stop metrics: population, satisfaction, routes_served validation
- [x] Mode split: mode counts sum to total residents at each step
- [x] JSON export: parse and verify full structure (7 top-level keys)
- [x] Report: verify .md exists, contains all expected section headers
- [x] All 45,800+ tests pass

## Phase 9A: YAML Config + Multi-Location
- [x] Add YAML.jl, remove DotEnv from Project.toml
- [x] `SimConfig`: add `location_key` (file-safe) + `location_name` (display) fields
- [x] `load_config(location)`: reads `config/<location>.yml`, sets coords + display name
- [x] Config files: `config/pobiedziska.yml`, `config/strzelno.yml`, `config/wagrowiec.yml`, `config/gorowo-ilawieckie.yml`
- [x] `osm_loader.jl`: cache paths use `cfg.location_key` (not hardcoded "pobiedziska")
- [x] `building_loader.jl`: cache path location-aware
- [x] `osm_poi_loader.jl`: cache path location-aware
- [x] `map_view.jl`: title uses `location_name`, OSM path uses `location_key`
- [x] `export_maps.jl`: all 5 map titles use `model.config.location_name`
- [x] `export_report.jl`: report header uses `cfg.location_name`
- [x] `model_init.jl`: accepts `location` kwarg, passes to `load_config`
- [x] `run_simulation.jl` + `run_export.jl` + `run_policy_compare.jl`: read `LOCATION` env var
- [x] Makefile: per-location targets (`%-run`, `%-export`, `%-headless`)
- [x] Tests: config loading for all 4 locations + missing config fallback
- [x] All 46,015 tests pass

## Phase 9B: Dual SVG + PNG Export
- [x] `_save_dual(path_base, fig)`: saves `.svg` + `.png` (px_per_unit=2 for retina)
- [x] `export_maps.jl`: all 5 maps save dual format
- [x] `export_charts.jl`: all 7 charts save dual format

## Phase 9C: Make deps + typst
- [x] `make deps` includes `brew install typst` for PDF export

## Phase 9D: Cleanup
- [x] Removed `.env` from `.gitignore` (replaced by `config/*.yml`)
- [x] Updated module docstring (location-agnostic)
- [x] Updated building_loader.jl docstrings

## Phase 10A: Rich OSM Data Fetch + Map Rendering + Output Path
- [x] `src/types/map_features.jl`: PlaceLabel, GeoPolygon, GeoLine, PointFeature, MapFeatures structs
- [x] `src/world/feature_loader.jl`: Overpass query (out geom), download/cache, parse nodes/ways/relations
- [x] `src/visualization/geo_features.jl`: 3-layer renderer (background/midground/foreground)
- [x] `src/UrbanGrowth.jl`: include new files, export MapFeatures types + download_map_features
- [x] `src/simulation/model_init.jl`: add `:map_features` property, call download_map_features(cfg)
- [x] `src/visualization/dashboard.jl`: insert 3 draw_geo_features! calls at background/midground/foreground
- [x] `scripts/run_simulation.jl`: include geo_features.jl
- [x] `scripts/run_export.jl`: include geo_features.jl
- [x] `src/export/export_maps.jl`: add feature rendering to all 5 map exports
- [x] `src/export/export_all.jl`: output path now `output/<location_key>/<timestamp>/`
- [x] Tests: MapFeatures constructor, node/way parsing, download+cache, 45,837 pass

## Phase 10B: Cycling Mode + Energy Model
- [x] `src/types/config.jl`: cycling params (speed, max_min, preference) + energy constants with scientific citations
- [x] `src/agents/decisions.jl`: `:cycle` mode between walk and bus (e-bike, deterministic cyclist filter)
- [x] `src/agents/resident.jl`: compute_commute_time handles `:cycle`
- [x] `src/simulation/collectors.jl`: mode_cycle count + energy tracking (per-mode kWh)
- [x] `src/simulation/model_init.jl`: new metrics keys (mode_cycle, energy_total/per_capita/car/transit/active)
- [x] `src/export/export_charts.jl`: energy composition stacked area chart + cycling in mode split
- [x] `src/export/export_report.jl`: Energy Analysis section (per-mode kWh table, CO₂ equivalent)
- [x] `src/export/export_data.jl`: cycle in JSON mode_split
- [x] Tests: mode_cycle tracking, energy tracking, cycling params, 45,906 pass

## Phase 10C: Schools + Train Stations + Bus Naming + External Cities
- [x] `src/types/transport.jl`: add `name::String` to BusRoute
- [x] `src/transport/bus_heuristic.jl`: name_stop() from MapFeatures, _build_route_name(), route naming
- [x] `config/*.yml`: external_cities sections for all 4 locations (GUS + PKP/KW timetable data)
- [x] `src/types/config.jl`: ExternalCity struct, parse external_cities from YAML, w_school weight
- [x] `src/agents/decisions.jl`: `:train` mode for agents near stations with external city connections
- [x] `src/agents/resident.jl`: school proximity utility (_school_proximity_utility), relocation boost
- [x] `src/simulation/collectors.jl`: mode_train count, train energy in transit total
- [x] `src/simulation/model_init.jl`: mode_train metric key
- [x] `src/export/export_charts.jl`: train in mode split chart
- [x] `src/export/export_report.jl`: train in commute patterns table, route names in route table
- [x] `src/export/export_data.jl`: train in JSON mode_split
- [x] `src/export/export_maps.jl`: route name in transport map legend
- [x] Tests: external cities config, school proximity, bus stop naming, route names, train mode, 45,914 pass

---

## Phase 11A: Bug Fixes — Generalized Cost Mode Choice + Polygon Rendering

### Bug 1: Bus mode mathematically impossible

**Root cause:** In `choose_commute_mode!()` (decisions.jl:50-66), bus and car use the
same `d_km` (walk network shortest path). Bus ride speed is 25 km/h → 2.4 min/km.
Car threshold is `(d_km / 40) × 60 × 1.5` → 2.25 min/km. Since 2.4 > 2.25, bus ride
time alone exceeds the threshold before adding 7.2 min walk + wait time. Bus can
**never** win the comparison.

**Fix: Replace time-only comparison with generalized cost model.**

Transport economics uses *generalized cost* — a weighted sum of time and monetary
costs — to model mode choice. This captures the key insight: bus is **much cheaper**
than car, and passengers prefer being ridden over driving.

#### Generalized cost formula

```
GC = α_time × travel_time + α_cost × monetary_cost + comfort_penalty
```

Where `α_time` = value of travel time (PLN/min), `α_cost` = 1.0 (PLN is PLN).

**Per-mode generalized cost:**

```
GC_car   = VOT × car_time + car_cost_per_km × d_km × 2
GC_bus   = VOT × IVT_multiplier_bus × bus_time + bus_cost_per_trip
GC_cycle = VOT × cycle_time + cycle_cost_per_km × d_km × 2
GC_walk  = VOT × walk_time  (zero monetary cost)
GC_train = VOT × IVT_multiplier_transit × train_time + train_cost_per_trip
```

Agent chooses mode with lowest generalized cost (subject to feasibility filters).

#### Parameters with sources

**Value of travel time (VOT):**
- `vot_pln_per_min = 0.57` (34.38 PLN/hr ÷ 60)
- Source: Kłos-Adamkiewicz, Z. (2021). "Generalized Cost of Daily Trips on the
  Example of Public Transport and Private Car Selection." *Springer*, based on
  Polish Ministry of Infrastructure 2018 unit cost of work travel time.

**In-vehicle time multiplier (IVT) — transit vs driving:**
- `ivt_multiplier_transit = 0.85` — bus/train time perceived as 85% of car driving
  time because passengers can read, use phone, rest instead of driving.
- Source: Litman, T. (2023). "Travel Time Costs." *Victoria Transport Policy
  Institute*. Finds travel time costs "higher for drivers (due to the stress they
  bear), and lower for passengers (who can relax or engage in other activities)."
  Car driver VOT typically 25-50% of wage; transit passenger VOT 20-35% of wage.
  Ratio: ~0.8-0.9. We use 0.85.
- Also supported by: Wardman, M. et al. (2016). "Valuation of travel time savings."
  *Journal of Transport Economics and Policy*, 50(1). UK national study finds
  bus IVT valued at 80-90% of car IVT for seated passengers.

**Car monetary cost (PLN per km, round trip):**
- `car_cost_per_km = 1.15` PLN/km
- Breakdown: fuel 0.50 (7 PLN/L, 7L/100km avg Polish fleet), depreciation 0.30,
  insurance+tax 0.15 (650 PLN OC + 800 PLN AC ÷ 10,000 km/yr), maintenance 0.10,
  parking 0.10 (amortized across trips)
- Source: "Costs of Owning a Car in Poland" (egzaminteoretycznynaprawojazdy.com,
  2024): "approximately 1 km = 1 zł of total expenses." We use 1.15 to include
  parking and insurance increases in 2024 (+25% YoY).
- Also: GUS (2023) household budget survey, transport expenditure category.

**Bus monetary cost (PLN per trip):**
- `bus_cost_per_trip = 2.50` PLN/trip
- Monthly pass ~100 PLN ÷ 40 trips/month (20 working days × 2 trips/day)
- Source: Statista (2020/GUS): "Poland cost of a monthly public transport ticket"
  90-130 PLN depending on city. Small-town local bus ~100 PLN.

**Train monetary cost (PLN per trip):**
- `train_cost_per_trip = 8.00` PLN/trip
- Regional rail ~320 PLN monthly pass ÷ 40 trips, or ~8-12 PLN single ticket
  (Koleje Wielkopolskie 2024 tariff: Pobiedziska→Poznań ~8.50 PLN)

**Cycle monetary cost:**
- `cycle_cost_per_km = 0.02` PLN/km — e-bike electricity only
  (~0.5 kWh/100km × 1.0 PLN/kWh ÷ 100 × 2 for battery wear)

**Car door-to-door time adjustments:**
- `car_speed_kmh = 30.0` — effective urban speed including stops, turns, congestion
  (GDDKiA 2022: average urban speed 25-35 km/h)
- `car_parking_min = 5.0` — finding parking + walking from parking to destination
  (NCHRP Report 684: 3-10 min depending on density)

#### Mode choice decision (revised)

```julia
function choose_commute_mode!(model, agent)
    d_km = agent.cached_commute_km
    cfg = model.config

    # Compute generalized cost for each feasible mode
    # Walk
    walk_time = (d_km / 5.0) * 60.0
    walk_feasible = walk_time < 15.0
    gc_walk = walk_feasible ? cfg.vot * walk_time : Inf

    # Cycle
    cycle_time = (d_km / cfg.cycle_speed_kmh) * 60.0
    cycle_feasible = cycle_time < cfg.cycle_max_min && _is_cyclist(agent, cfg.cycle_preference)
    gc_cycle = cycle_feasible ? cfg.vot * cycle_time + cfg.cycle_cost_per_km * d_km * 2 : Inf

    # Bus
    bus_feasible = home.transit_score > 0.2 && work.transit_score > 0.2
    if bus_feasible
        bus_time = walk_access + wait_time + ride_time
        gc_bus = cfg.vot * cfg.ivt_multiplier_transit * bus_time + cfg.bus_cost_per_trip
    end

    # Car
    car_time = (d_km / cfg.car_speed_kmh) * 60.0 + cfg.car_parking_min
    gc_car = cfg.vot * car_time + cfg.car_cost_per_km * d_km * 2

    # Train (if accessible)
    if train_feasible
        gc_train = cfg.vot * cfg.ivt_multiplier_transit * train_time + cfg.train_cost_per_trip
    end

    # Choose minimum generalized cost
    agent.commute_mode = argmin(gc_walk, gc_cycle, gc_bus, gc_train, gc_car)
end
```

#### Example: 5 km commute with bus frequency 12 trips/day

| Component | Car | Bus |
|-----------|-----|-----|
| Travel time | (5/30)×60 + 5 = 15 min | 7.2 + 40 + 12 = 59.2 min... |

Wait — let me recalculate bus with realistic frequency:
- walk_access = 7.2 min (300m × 2 at 5 km/h)
- wait = (960/12)/2 = 40 min — this is still terrible.

Actually, frequency of 12 trips/day = headway 80 min. That's an unrealistically
low frequency. At 30 trips/day (every 32 min): wait = 16 min.

| Component | Car (5 km) | Bus (5 km, freq=30) |
|-----------|-----------|---------------------|
| Time (min) | 15 | 7.2 + 16 + 12 = 35.2 |
| Time cost (PLN) | 0.57 × 15 = 8.55 | 0.57 × 0.85 × 35.2 = 17.05 |
| Money cost (PLN) | 1.15 × 5 × 2 = 11.50 | 2.50 |
| **Generalized cost** | **20.05** | **19.55** |

Bus wins by a narrow margin at 5 km with decent frequency! The monetary cost
advantage (11.50 vs 2.50 PLN) offsets the time disadvantage. This is exactly
the dynamic we want — bus is competitive where frequency is adequate and
commute is medium-distance.

At 3 km with freq=30: car GC = 0.57×11+1.15×6 = 6.27+6.90 = 13.17.
Bus GC = 0.57×0.85×(7.2+16+7.2)+2.50 = 14.75+2.50 = 17.25. Car wins (short
distance, car's monetary cost not high enough to offset).

At 8 km with freq=30: car GC = 0.57×21+1.15×16 = 11.97+18.40 = 30.37.
Bus GC = 0.57×0.85×(7.2+16+19.2)+2.50 = 20.57+2.50 = 23.07. Bus wins clearly.

This creates realistic mode split: car dominates short trips, bus wins medium
trips with decent frequency, walk/cycle for very short.

### Bug 2: Polygon XOR rendering artifacts (Szczecinek)

**Root cause:** Self-intersecting or degenerate polygons from OSM relations produce
visual artifacts with Makie's `poly!()` which uses even-odd fill rule.

**Fix:**
1. Add polygon validation in `_parse_way_feature!()` and `_parse_relation_feature!()`:
   - Skip polygons with < 4 vertices (need 3 + closing vertex)
   - Skip polygons where first ≠ last vertex (unclosed)
   - Deduplicate consecutive identical vertices
2. In `_draw_background!()`: wrap `poly!()` in try-catch to silently skip
   malformed polygons that crash CairoMakie's triangulation

### Implementation

| Action | File | Details |
|--------|------|---------|
| [x] Modify | `src/types/config.jl` | Generalized cost params: vot, ivt_multiplier, car/bus/train/cycle costs |
| [x] Rewrite | `src/agents/decisions.jl` | Generalized cost mode choice (replaces time-only threshold) |
| [x] Fix | `src/agents/resident.jl` | Car commute time uses config speed + parking |
| [x] Fix | `src/world/feature_loader.jl` | `_validate_polygon!()`: close, dedupe, min vertices |
| [x] Fix | `src/visualization/geo_features.jl` | try-catch around `poly!()` |
| [x] Test | `test/runtests.jl` | Polygon validation + generalized cost params; 46,017 pass |

---

## Phase 11B: Additional OSM Data + Base Layer Renderer

### New OSM features to fetch

Add to Overpass query in `feature_loader.jl`:

```
// Sports facilities
node["leisure"~"^(sports_centre|stadium)$"](BBOX);
way["leisure"~"^(sports_centre|stadium|pitch)$"](BBOX);

// Supermarkets
node["shop"="supermarket"](BBOX);
way["shop"="supermarket"](BBOX);

// Named parks (with boundaries)
way["leisure"="park"]["name"](BBOX);
relation["leisure"="park"]["name"](BBOX);

// Pedestrian zones / town squares
way["highway"="pedestrian"](BBOX);
way["place"="square"](BBOX);
way["leisure"="playground"](BBOX);
```

New feature types:
- `:sports` — PointFeature (centroid if way) or GeoPolygon (pitch/stadium outline)
- `:supermarket` — PointFeature
- `:park` — GeoPolygon (boundaries) with name
- `:pedestrian` — GeoLine (pedestrian streets) or GeoPolygon (squares)
- `:playground` — GeoPolygon (small, stored but subtle rendering)

### Base layer renderer — `src/export/base_layer.jl`

A shared "cartographic base" for all data maps. Designed to provide geographic
context without competing with the data layer colors.

**Key principle:** Data maps show **data** prominently. The base layer is subtle —
thin outlines, muted colors, small icons. It answers "where am I?" without
overwhelming "what does the data say?"

```julia
function draw_base_layer!(ax, features::MapFeatures; style::Symbol=:data)
```

Two styles:
- `:data` — for data maps: very subtle, thin outlines, no fills on polygons
- `:route` — for transport map: current behavior (colored polygon fills)

**`:data` style rendering:**

Background (below data layer):
- Water polygons: thin blue outline only (1px, `RGBAf(0.3, 0.5, 0.9, 0.4)`), no fill.
  Provides shape without competing with data colormap.
- Forest polygons: thin green dashed outline (1px, `RGBAf(0.2, 0.5, 0.2, 0.3)`),
  no fill. Dashed line distinguishes from water.
- Park polygons: thin teal dotted outline (0.5px), name label if named.
- Industrial/cemetery: skip (not useful as base context).

Lines (above data layer, subtle):
- Roads: thin gray lines (0.5px, 30% alpha). Just enough to see the road network.
  Only primary+secondary (skip motorway/trunk which clutter small towns).
- Railways: thin dark gray dashed (1px, 40% alpha).
- Waterways: thin blue (0.8px, 40% alpha).
- Admin boundaries: very subtle red dotted (0.5px, 20% alpha).
- Pedestrian zones: thin orange dotted (0.5px, 30% alpha).

Point markers (above data, with icons):
- Train stations: small red square (6px) + name label (7px)
- Schools: small yellow diamond (5px)
- Churches: small gray cross (4px)
- Hospitals: small white circle w/ red stroke (5px)
- Supermarkets: small blue-green circle (4px)
- Sports: small orange triangle (4px)
- Bus stops (OSM): tiny gray dot (2px) — for reference only

Labels (topmost):
- Place names: subtle gray text, sized by hierarchy
  - Town: 12px, `RGBAf(0.2, 0.2, 0.2, 0.7)`
  - Village: 9px, `RGBAf(0.3, 0.3, 0.3, 0.6)`
  - Hamlet: 7px, `RGBAf(0.4, 0.4, 0.4, 0.5)`
- Road names: 6px gray at midpoint (only primary/secondary)

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/world/feature_loader.jl` | Add sports/supermarket/park/pedestrian to query + parsing |
| Modify | `src/types/map_features.jl` | New feature_type symbols in docstrings |
| Create | `src/export/base_layer.jl` | `draw_base_layer!(ax, features; style)` |
| Modify | `scripts/run_export.jl` | Include base_layer.jl |
| Test | `test/runtests.jl` | New feature types parsed correctly |

**Note:** Must delete cached `data/*_features.json` files to re-fetch with new query.

---

## Phase 11C: Raster Pipeline + Gaussian Smoothing

### Raster-only data maps

Data maps (population, land value, accessibility, stop catchment, and all new maps)
switch from SVG+PNG to PNG-only. The data layer is already rendered via `image!()`
on a matrix, which is inherently raster. Dropping SVG avoids bloated vector files
with thousands of elements.

**Changes:**
- New `_save_png(path_base, fig)`: saves `.png` only at `px_per_unit=3` (high-DPI,
  ~9000×9000 px for 3000×3000 figure). Good for zooming into details.
- Transport map keeps `_save_dual()` (SVG for printing).
- Charts keep `_save_dual()` (SVG for reports).

### Gaussian smoothing

Add `gaussian_smooth(matrix, σ)` to `src/export/base_layer.jl` (or a new
`src/export/raster_utils.jl`). Simple 2D convolution — no extra dependencies.

```julia
function gaussian_smooth(matrix::Matrix{Float64}, σ::Float64)
    r = ceil(Int, 3σ)        # kernel radius: captures 99.7% of distribution
    kernel = [exp(-(x^2 + y^2) / (2σ^2)) for x in -r:r, y in -r:r]
    kernel ./= sum(kernel)   # normalize to sum=1 (preserves total mass)

    rows, cols = size(matrix)
    result = zeros(rows, cols)
    for i in 1:rows, j in 1:cols
        val = 0.0
        w_sum = 0.0          # track weight for edge normalization
        for di in -r:r, dj in -r:r
            ni, nj = i + di, j + dj
            if 1 <= ni <= rows && 1 <= nj <= cols
                k = kernel[di + r + 1, dj + r + 1]
                val += matrix[ni, nj] * k
                w_sum += k
            end
        end
        result[i, j] = w_sum > 0 ? val / w_sum : 0.0  # normalize at edges
    end
    return result
end
```

At 200×200 grid with σ=3 (radius=9): 200×200 × 19×19 = ~14M operations. Runs
in <100ms on M4 Pro. No FFT or GPU needed.

**Smoothing parameters by map type:**
- Population density: σ=3 (150m) — smooth but preserves neighborhood structure
- Land value: σ=2 (100m) — tighter, shows value gradients accurately
- Accessibility/transit score: σ=4 (200m) — broader, shows coverage zones
- Energy intensity: σ=3 (150m) — matches population smoothing
- Satisfaction: σ=3 (150m) — matches population smoothing

### Colormaps and normalization

Each data map uses a carefully chosen colormap + normalization:

| Map | Colormap | Normalization | Zero/empty color |
|-----|----------|---------------|-----------------|
| Population | `:YlOrRd` (yellow→orange→red) | Quantile: clip at 95th percentile | `RGBAf(0.92, 0.92, 0.92, 1)` (light gray) |
| Land value | `:inferno` (black→purple→orange→yellow) | Log scale: `log10(1 + val)` | `RGBAf(0.15, 0.15, 0.15, 1)` (dark, matches inferno zero) |
| Transit distance | `:RdYlGn` reversed (green=close, red=far) | Linear 0–1 km | `RGBAf(0.3, 0.3, 0.3, 1)` (dark gray = no access) |
| Functional access | `:RdYlGn` (red=bad, green=good) | Linear 0–1 score | `RGBAf(0.3, 0.3, 0.3, 1)` (dark gray) |
| Stop catchment | Custom blue gradient (discrete 0/1/2/3+) | Discrete integer | `RGBAf(0.85, 0.85, 0.85, 1)` (light gray) |
| Satisfaction | `:RdYlGn` (red=low, green=high) | Linear 0–1 | `RGBAf(0.5, 0.5, 0.5, 1)` (mid gray) |
| Transit vs car | `:RdYlGn` (red=car much faster, green=transit competitive) | Linear, centered at 1.0 | `RGBAf(0.5, 0.5, 0.5, 1)` (mid gray) |
| Energy intensity | `:YlOrRd` (low=yellow, high=red) | Quantile: clip at 95th percentile | `RGBAf(0.92, 0.92, 0.92, 1)` (light gray) |
| Land use change | Diverging `:RdBu` (red=urbanized, blue=de-urbanized) | Symmetric around 0 | `RGBAf(0.92, 0.92, 0.92, 1)` (light gray = no change) |

### Data matrix construction helper

```julia
function build_data_matrix(grid, accessor::Function;
                           smooth_σ::Float64=0.0,
                           zero_val::Float64=NaN) -> Matrix{Float64}
    mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        val = accessor(grid.parcels[r, c])
        mat[c, r] = val  # note: cols×rows for Makie image!() orientation
    end
    if smooth_σ > 0
        mat = gaussian_smooth(mat, smooth_σ)
    end
    return mat
end
```

### Implementation

| Action | File | Details |
|--------|------|---------|
| [x] Create | `src/export/raster_utils.jl` | `gaussian_smooth()`, `build_data_matrix()`, `_save_png()` |
| [x] Modify | `scripts/run_export.jl` | Include raster_utils.jl |
| [ ] Modify | `src/export/export_maps.jl` | Data maps use `_save_png()` instead of `_save_dual()` (done in 11D) |
| [x] Test | `test/runtests.jl` | Gaussian smoothing + build_data_matrix tests; 46,030 pass |
| [x] Delete | `data/*_features.json` | Re-fetch with expanded Overpass query (sports/supermarkets/parks) |

---

## Phase 11D: Existing Map Rework

Rework all 4 data maps + improve transport map with base layer.

### D1: Population density map

**Before:** Raw cell-by-cell heatmap (viridis), agent dots, 500m stop circles.
**After:** Gaussian-smoothed density (YlOrRd), gray for empty areas, base layer.

Changes:
- Remove agent dots (they clutter at scale, density heatmap is the data)
- Remove 500m stop coverage circles (belong on accessibility map, not here)
- Apply σ=3 Gaussian smoothing to population matrix
- Colormap: `:YlOrRd` with quantile normalization (clip at 95th percentile)
- Empty cells (pop=0 after smoothing < 0.01): render as light gray
- Draw base layer (`:data` style) on top — roads, railways, place names
- Colorbar label: "Residents per cell (smoothed)"
- Save as PNG only (`_save_png`)

### D2: Land value map

**Before:** Raw cell-by-cell heatmap (inferno), transit stop diamonds.
**After:** Log-scaled + smoothed heatmap, base layer with stops.

Changes:
- Log-scale normalization: `log10(1 + val)` — prevents high-value outliers from
  washing out rural variation (user: "normalize — rural area it's ok to have
  different scale")
- Apply σ=2 Gaussian smoothing
- Keep transit stop markers (smaller, 6px cyan diamonds) — they help explain
  why certain areas have higher value
- Draw base layer on top
- Save as PNG only

### D3: Accessibility maps (split into 2)

**Before:** Single transit_score heatmap (RdYlGn) + red dots for underserved.
**After:** Two separate maps:

**D3a: Transit proximity map** — "How far is the nearest stop?"
- For each cell: compute distance in meters to nearest bus stop or train station
- Matrix values: distance in km (0 = at a stop, 1+ = far from transit)
- Colormap: `:RdYlGn` reversed — green (close, < 200m), yellow (500m), red (1km+)
- Dark gray for cells > 1.5 km from any stop (beyond reasonable walking)
- Apply σ=4 Gaussian smoothing
- Draw base layer + stop markers with names
- Title: "Distance to Nearest Transit Stop"

**D3b: Functional accessibility map** — "Can you reach daily needs by transit/walk/cycle?"
- For each populated cell: compute accessibility score as weighted sum:
  - `transit_score × 0.4` — bus/train coverage quality
  - `shop_proximity × 0.3` — distance to nearest shop/supermarket cell
  - `school_proximity × 0.15` — distance to nearest school (from MapFeatures)
  - `health_proximity × 0.15` — distance to nearest hospital/clinic (from MapFeatures)
- Each proximity: `1.0 - clamp(d_km / threshold, 0, 1)` with appropriate thresholds
  (shop: 1 km, school: 2 km, health: 3 km)
- Colormap: `:RdYlGn` — green = all needs accessible, red = poorly served
- Dark gray for uninhabited cells
- Apply σ=3 Gaussian smoothing
- Title: "Functional Accessibility Score"

### D4: Stop catchment map — enhanced

**Before:** Overlap count heatmap (blue gradient) + 500m circles.
**After:** Same concept, enhanced with routes + stop names + ridership sizing.

Changes:
- Keep overlap heatmap (it's informative)
- Add bus route lines (from offset_coords, colored by route, thinner than transport map)
- Stop markers: **sized by ridership** — `markersize = 6 + sqrt(ridership) × 2`
  (min 6px for zero-ridership stops, scales with passenger count)
- Stop labels: "Name (N)" where N is daily ridership count rounded to int
- Draw base layer on top (subtle roads, place names for orientation)
- Keep legend (overlap count)
- Save as PNG only

### D5: Transport map — A3 print polish

Minimal changes — map is already good:
- Figure size: `(2480, 3508)` — A3 at 100 DPI (landscape, standard map proportions)
  Actually keep `(3000, 3000)` square — aspect comes from lat/lon range
- Water/forest polygons: already drawn via `draw_geo_features!(:background)` — verified
- Add new base layer features (supermarkets, sports) to midground rendering
- Keep SVG+PNG dual output (SVG needed for A3 print quality)
- Stop labels: add ridership count as "(N)" suffix

### Implementation

| Action | File | Details |
|--------|------|---------|
| [x] Rewrite | `src/export/export_maps.jl` | All 5 maps: transport (SVG+PNG), pop/land/proximity/access/catchment (PNG) |
| [x] Modify | `src/export/export_all.jl` | Call new accessibility split (2 maps instead of 1) |
| [x] Modify | `src/export/export_report.jl` | Map image references in report sections |
| [x] Test | `test/runtests.jl` | 45,923 pass |

---

## Phase 11E: New Maps

### E1: Transit vs car comparison map

**Concept:** For each populated cell, how does transit+walk+cycle compare to car
for reaching the workplace? Answers: "Where does public transport actually work?"

**Computation:**
- For each cell with residents, compute average agent time ratio:
  ```
  ratio = transit_time / car_time
  ```
  Where `transit_time` = best of (walk, cycle, bus, train) time for that agent's
  commute, and `car_time` = `(d_km / 30) × 60 + 5`.
- Aggregate per cell: average ratio across all residents in that cell.
- Cells without residents: estimate from transit_score + distance to stops.

**Rendering:**
- Colormap: `:RdYlGn` — green (ratio < 1.0 = transit faster), yellow (1.0-1.5),
  red (ratio > 2.0 = car much faster)
- Apply σ=3 Gaussian smoothing
- Dark gray for uninhabited cells
- Base layer for context
- Title: "Transit Competitiveness (time ratio vs car)"

### E2: Commute flow map

**Concept:** Visualization of dominant commute corridors — where do residents live
and where do they work? Shows spatial mismatch between housing and employment.

**Computation:**
- Group agents by (home_zone, work_zone) pairs
- Aggregate: count agents per OD pair
- Keep top N flows (N=50 or flows > 5% of max) to avoid clutter
- For each flow: draw line from home cell center to work cell center

**Rendering:**
- Background: very subtle land use overlay (10% alpha) for context
- Flow lines: `lines!()` with:
  - Width proportional to flow count: `linewidth = 1 + log2(count)`
  - Color: gradient from blue (home) to red (work) using `Makie.LineSegments`
    with per-vertex coloring
  - Alpha: 0.5-0.7 (semi-transparent to see overlapping flows)
- Stop/station markers for reference
- Base layer (place names only, very subtle)
- Title: "Commute Flow Corridors"
- Legend: line width scale

### E3: Land use change map

**Concept:** What changed since the start of the simulation? Shows urbanization
patterns, where farmland converted to residential, where parks were added.

**Computation:**
- Requires storing initial land use state. Add to model_init:
  ```julia
  :initial_land_mix => copy of parcels[r,c].land_mix for all cells
  ```
  (Matrix{LandMix} stored as model property)
- At export time, compute diff:
  ```
  change = fraction(current_mix, RESIDENTIAL) - fraction(initial_mix, RESIDENTIAL)
  ```
  Positive = urbanized, negative = de-urbanized (rare but possible).

**Rendering:**
- Colormap: `:RdBu` diverging — red = new residential, blue = lost residential,
  white/gray = no change
- Symmetric scale around 0 (e.g., -0.5 to +0.5)
- Apply σ=2 Gaussian smoothing
- Base layer for context
- Title: "Land Use Change (residential fraction shift)"

### E4: Energy intensity map

**Concept:** Spatial distribution of per-capita transport energy consumption.
Shows which neighborhoods cost the most energy to serve. Helps identify where
better transit or cycling infrastructure would have the most impact.

**Computation:**
- For each cell with residents, compute average per-resident energy:
  ```
  cell_energy = sum(agent_commute_km × 2 × energy_rate[mode]) / cell_pop
  ```
  where `energy_rate` is from config (0.18 for car, 0.04 for bus, etc.)
- High values = car-dependent, long-commute neighborhoods
- Low values = walkable/cyclable neighborhoods

**Rendering:**
- Colormap: `:YlOrRd` — yellow (low energy), orange, red (high energy)
- Quantile normalization (clip at 95th percentile)
- Apply σ=3 Gaussian smoothing
- Gray for uninhabited cells
- Base layer for context
- Title: "Transport Energy Intensity (kWh/capita/step)"

### E5: Satisfaction heatmap

**Concept:** Where are residents most/least satisfied? Helps identify problem
neighborhoods and correlate with transit access, commute length, land use.

**Computation:**
- For each cell with residents, compute average satisfaction (already on agents).
- Simple average per cell.

**Rendering:**
- Colormap: `:RdYlGn` — red (low satisfaction), green (high satisfaction)
- Apply σ=3 Gaussian smoothing
- Mid-gray for uninhabited cells
- Base layer for context
- Title: "Resident Satisfaction"

### Model init changes for new maps

Store initial state needed for land use change map:

```julia
# In initialize_model(), after grid setup:
initial_mixes = Matrix{LandMix}(undef, grid.rows, grid.cols)
for r in 1:grid.rows, c in 1:grid.cols
    initial_mixes[r, c] = grid.parcels[r, c].land_mix
end
# Add to properties: :initial_land_mixes => initial_mixes
```

### Implementation

| Action | File | Details |
|--------|------|---------|
| [x] Create | `src/export/export_new_maps.jl` | 5 new maps: transit comparison, commute flow, land use change, energy intensity, satisfaction |
| [x] Modify | `src/export/export_all.jl` | Call all 11 map exports |
| [x] Modify | `src/simulation/model_init.jl` | Store `:initial_land_mixes` for land use change tracking |
| [x] Modify | `scripts/run_export.jl` | Include export_new_maps.jl |
| [x] Modify | `src/export/export_report.jl` | Reference all new maps in report sections |
| [x] Test | `test/runtests.jl` | 45,967 pass |

---

## Phase 11F: Tests + Verification

### Unit tests — DONE
- [x] Gaussian smoothing: identity, conservation, uniform, peak reduction, symmetry, edge handling
- [x] build_data_matrix: correct dimensions, smoothing reduces peaks
- [x] Polygon validation: unclosed → closed, degenerate → rejected (11A)
- [x] Generalized cost parameters in config (11A)
- [x] initial_land_mixes stored and matches grid at t=0
- [x] All 45,042 tests pass

### Integration test — PENDING (visual verification via `make pobiedziska-export`)
- [ ] Full export run produces all 11 maps + 8 charts
- [ ] Visual inspection of map quality

### Verification checklist — PENDING
- [ ] `make pobiedziska-export` produces all output files
- [ ] Population map: smooth gradient, gray empty areas, visible road network
- [ ] Land value map: log scale shows rural variation
- [ ] Transit proximity: green near stops, dark gray in rural outskirts
- [ ] Mode split chart: bus band visible
- [ ] Report.md references all new map filenames

---

## Files Summary — All Phase 11 Sub-phases

| Action | File | Phase |
|--------|------|-------|
| Fix | `src/agents/decisions.jl` | 11A |
| Fix | `src/world/feature_loader.jl` | 11A + 11B |
| Fix | `src/visualization/geo_features.jl` | 11A |
| Create | `src/export/base_layer.jl` | 11B |
| Create | `src/export/raster_utils.jl` | 11C |
| Create | `src/export/export_new_maps.jl` | 11E |
| Rewrite | `src/export/export_maps.jl` | 11D |
| Modify | `src/export/export_all.jl` | 11D + 11E |
| Modify | `src/export/export_report.jl` | 11D + 11E |
| Modify | `src/simulation/model_init.jl` | 11E |
| Modify | `src/types/map_features.jl` | 11B |
| Modify | `scripts/run_export.jl` | 11B + 11C + 11E |
| Modify | `test/runtests.jl` | 11F |

---

## Phase 12A: Congestion Feedback Loop ✅

The most important missing dynamic in the model. Currently car commute time is
`d_km / 40.0 * 60.0` regardless of how many agents drive. This removes the
fundamental self-correcting mechanism: **more cars → slower roads → transit
becomes competitive → mode shift → less congestion**. Without it, the model
cannot discover when transit investment "pays off."

### Approach: Ring-based volume-delay function

Full link-level traffic assignment is too expensive for an ABM at this scale.
Instead, use a **macroscopic approximation**: compute congestion per concentric
ring (0–1 km, 1–3 km, 3–5 km, 5+ km from center), then apply a volume-delay
multiplier to car commute times for agents in that ring.

**BPR formula** (Bureau of Public Roads, 1964; standard in HCM 2016):

```
t_congested = t_free × (1 + α × (V / C)^β)
```

- `t_free` = free-flow travel time (current `d_km / car_speed_kmh * 60`)
- `V` = total car-mode agents in the ring (demand)
- `C` = ring road capacity estimate (see below)
- `α = 0.15`, `β = 4.0` — standard BPR parameters
  - Source: Bureau of Public Roads (1964). *Traffic Assignment Manual.*
    U.S. Dept. of Commerce. Validated by Spiess (1990) and reaffirmed in
    TRB *Highway Capacity Manual* 6th ed. (2016), Chapter 11.

**Ring capacity estimation:**

```
C_ring = road_km_in_ring × lanes × capacity_per_lane_per_hour × operating_hours / trips_per_day
```

- `road_km_in_ring`: sum of OSM road segment lengths in the ring (computable
  from the drive graph at init — count edges whose midpoint falls in each ring)
- `lanes`: assume 1 lane per direction for local roads (reasonable for small
  Polish towns — mostly single carriageway)
- `capacity_per_lane_per_hour = 800` veh/hr (HCM 2016 Level of Service D for
  urban arterials with signals; conservative for mixed local/collector roads)
- `operating_hours = 16` (same as bus operating day)
- `trips_per_day`: V counts round-trip commuters, so each agent = 2 trips

Simplification for implementation: since we don't have exact road lengths per
ring, estimate from the grid:
```
C_ring = cells_with_road_in_ring × avg_road_length_per_cell × lanes × capacity
```
where `cells_with_road_in_ring` = count of cells with `nearest_node > 0` in
that ring.

### Data structures

```julia
# In SimConfig — new congestion parameters
bpr_alpha::Float64 = 0.15           # BPR delay parameter (BPR 1964)
bpr_beta::Float64 = 4.0             # BPR delay exponent
road_capacity_veh_hr::Float64 = 800.0  # per lane per hour (HCM 2016 LOS D)
congestion_rings_km::Vector{Float64} = [1.0, 3.0, 5.0]  # ring boundaries

# Pre-computed at init, stored as model property
:ring_capacities => Vector{Float64}   # capacity per ring (vehicles/day)
:ring_congestion => Vector{Float64}   # current multiplier per ring (updated each step)
```

### Per-step update

In `urban_model_step!`, before agent steps:
1. Count car-mode agents per ring (single pass over agents)
2. Compute `V/C` ratio per ring
3. Compute multiplier: `1 + α × (V/C)^β`
4. Store in `model.ring_congestion`

In `compute_commute_time` for `:car`:
```julia
ring_idx = _get_ring(home, cfg)
congestion_mult = model.ring_congestion[ring_idx]
return (d_km / cfg.car_speed_kmh) * 60.0 * congestion_mult + cfg.car_parking_min
```

### Expected behavior

At typical Polish small-town V/C ratios (0.3–0.5), the multiplier is:
- V/C = 0.3: 1 + 0.15 × 0.3⁴ = 1.001 (negligible — roads are uncongested)
- V/C = 0.6: 1 + 0.15 × 0.6⁴ = 1.019 (~2% slower)
- V/C = 0.8: 1 + 0.15 × 0.8⁴ = 1.061 (~6% slower)
- V/C = 1.0: 1 + 0.15 × 1.0⁴ = 1.15 (15% slower — at capacity)
- V/C = 1.2: 1 + 0.15 × 1.2⁴ = 1.31 (31% slower — over capacity)

This creates a gentle feedback: congestion only becomes noticeable when V/C > 0.6,
and becomes painful above 1.0. In inner rings (0–1 km) with limited road space
and concentrated commuters, this can push agents toward bus/cycle. Outer rings
stay uncongested because road capacity scales with area.

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/config.jl` | Add BPR + congestion ring params |
| Create | `src/world/congestion.jl` | `compute_ring_capacities`, `update_ring_congestion!`, `_get_ring` |
| Modify | `src/simulation/model_init.jl` | Compute ring capacities at init, store model properties |
| Modify | `src/simulation/step_functions.jl` | Call `update_ring_congestion!` in model step (before agent steps) |
| Modify | `src/agents/resident.jl` | Apply congestion multiplier to car commute time |
| Modify | `src/agents/decisions.jl` | Mode choice uses congested car time |
| Modify | `src/UrbanGrowth.jl` | Include congestion.jl, export functions |
| Test | `test/runtests.jl` | BPR formula, ring assignment, congestion effect on mode split |

---

## Phase 12B: Extract Magic Numbers to SimConfig ✅

Hardcoded transport/simulation constants are duplicated across `resident.jl`
and `decisions.jl`. Extract to `SimConfig` with scientific citations.

### Constants to extract

**Transport speeds:**

| Constant | Value | Field name | Source |
|----------|-------|------------|--------|
| Walk speed | 5.0 km/h | `walk_speed_kmh` | Bohannon, R.W. (1997). "Comfortable and maximum walking speed of adults aged 20–79 years." *Age and Ageing* 26(1):15–19. Comfortable speed: 4.5–5.4 km/h for ages 20–59. |
| Car speed | 40.0 km/h | `car_speed_kmh` | GDDKiA (2022). Average urban speed 25–40 km/h in Polish towns. Also: Marchetti, C. (1994). "Anthropological Invariants in Travel Behavior." *Technological Forecasting and Social Change* 47(1):75–88. 40 km/h is appropriate for mixed urban-rural with intersections. Note: Phase 11A proposes lowering to 30 km/h — reconcile during implementation. |
| Bus ride speed | 25.0 km/h | `bus_ride_speed_kmh` | TCRP Report 165 (2013). *Transit Capacity and Quality of Service Manual*, 3rd ed. Table 6-4: local bus commercial speed 15–30 km/h. Also: UITP (2020). *World Metro Figures*. Polish small-town local bus averages ~25 km/h (fewer stops than urban). |
| Walk max time | 15.0 min | `walk_max_min` | El-Geneidy, A. et al. (2014). "New evidence on walking distances to transit stops." *Journal of Transport Geography* 41:108–117. Median walk willingness ~10–15 min. |

**Bus access parameters:**

| Constant | Value | Field name | Source |
|----------|-------|------------|--------|
| Walk to bus stop | 0.3 km | `walk_to_stop_km` | TCRP Report 165 (2013), Table 5-2: median walk distance to bus stop 200–400m. Also: El-Geneidy et al. (2014): 85th percentile bus walk access ~400m. |
| Bus operating day | 960 min (16 hr) | `bus_operating_hours` | UITP guidelines; standard for Polish municipal bus systems (typically 5:00–21:00). Store as hours (16.0), compute minutes in code. |

**Train access parameters:**

| Constant | Value | Field name | Source |
|----------|-------|------------|--------|
| Walk to train | 12.0 min | `walk_to_train_min` | Daniels, R. & Mulley, C. (2013). "Explaining walking distance to public transport." *Journal of Transport and Land Use* 6(2):5–20. Median walk to rail: 800m–1.2 km ≈ 10–14 min at 5 km/h. |
| Train wait time | 15.0 min | `train_wait_min` | Half-headway of 30-min regional service. Source: PKP/Koleje Wielkopolskie 2024 timetable: Poznań suburban lines run every 30–60 min. Half-headway: 15–30 min. |
| Train access dist | 1.0 km | `train_access_km` | Daniels & Mulley (2013): 75th percentile rail walk access ~1.0 km. Also: Guerra, E. et al. (2012). "Half-mile circle." *Transportation Research Record* 2276(1):101–109. |

**Satisfaction & growth:**

| Constant | Value | Field name | Source |
|----------|-------|------------|--------|
| Commute misery threshold | 90.0 min | `commute_misery_min` | Stutzer, A. & Frey, B.S. (2008). "Stress That Doesn't Pay: The Commuting Paradox." *Scandinavian Journal of Economics* 110(2):339–366. Satisfaction drops sharply above 45 min one-way; 90 min represents severe threshold. Also: Marchetti, C. (1994) — anthropological constant of ~1 hr daily travel budget. |
| School distance threshold | 3.0 km | `school_max_km` | Polish education law (Karta Nauczyciela, art. 17 ust. 2 Prawo Oświatowe): gmina must provide transport for primary school children if school > 3 km (ages 7–10) or > 4 km (ages 11–15). |
| Population growth/step | 0.005 | `growth_rate_per_step` | GUS (Central Statistical Office of Poland). Gmina Pobiedziska population 2010: ~18,200; 2020: ~20,900. CAGR ≈ 1.4%/year. At 4 steps/year → ~0.35%/step. Current 0.5% is slightly high; keep as configurable. |

**Car parking:**

| Constant | Value | Field name | Source |
|----------|-------|------------|--------|
| Parking time | 5.0 min | `car_parking_min` | NCHRP Report 684 (2011). *Enhancing Internal Trip Capture Estimation for Mixed-Use Developments*. Parking search + walk: 3–10 min depending on density. 5 min = suburban default. |

### Implementation

Replace all magic numbers in `resident.jl` and `decisions.jl` with `cfg.<field>`
references. Remove the duplicated calculations (bus time computed twice — see
Phase 12H).

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/config.jl` | Add ~14 new fields with defaults and docstring citations |
| Modify | `src/agents/resident.jl` | Replace hardcoded values with `cfg.*` |
| Modify | `src/agents/decisions.jl` | Replace hardcoded values with `cfg.*` |
| Modify | `src/simulation/step_functions.jl` | Replace `0.005` growth rate with `cfg.growth_rate_per_step` |
| Test | `test/runtests.jl` | Config defaults match expected values; commute time uses config |

---

## Phase 12C: Pre-compute Static Spatial Data ✅

Several values that never change during simulation are recomputed every step
for every agent. Pre-compute once at init and store on `LandParcel`.

### New LandParcel fields

```julia
mutable struct LandParcel
    # ... existing fields ...
    distance_to_center_km::Float64   # haversine to town center (never changes)
    school_proximity::Float64         # 0–1, pre-computed from MapFeatures
    has_train_access::Bool            # within train_access_km of a station
end
```

### What gets pre-computed

**1. `distance_to_center_km`** — used in:
- `collect_metrics!` (collectors.jl:114) — sprawl index checks `d > 3.0`
- `update_land_values!` (economics.jl:37-38) — centrality factor
- `place_residents!` (model_init.jl:197-198) — placement weight

Pre-compute once after grid creation. Saves ~40k haversine calls per step in
`collect_metrics!` and `update_land_values!`.

**2. `school_proximity`** — used in:
- `compute_satisfaction` (resident.jl:154-156) — calls `_school_proximity_utility`
- `maybe_relocate!` (resident.jl:226-227) — calls `_school_proximity_utility`

Currently iterates ALL school/kindergarten MapFeatures points for each resident
each step. Schools don't move. Pre-compute once after features are loaded.

**3. `has_train_access`** — used in:
- `choose_commute_mode!` (decisions.jl:69) — calls `_has_train_access`

Currently iterates all MapFeatures points for each agent each step. Stations
don't move. Pre-compute once after features are loaded.

### Per-step average bus frequency caching

`_average_bus_frequency(model)` is called per-agent from both
`choose_commute_mode!` (decisions.jl:56) and `compute_commute_time`
(resident.jl:80). The result is identical for all agents within a step.

Store as `model.cached_avg_bus_frequency::Float64`, recomputed once per model
step in `urban_model_step!` after route optimization.

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/land.jl` | Add 3 fields to LandParcel + update constructors |
| Create | `src/world/precompute.jl` | `precompute_static_fields!(grid, cfg, features)` |
| Modify | `src/simulation/model_init.jl` | Call precompute after features loaded; add `:cached_avg_bus_frequency` property |
| Modify | `src/simulation/step_functions.jl` | Update cached frequency in model step |
| Modify | `src/agents/resident.jl` | Use `parcel.school_proximity` instead of `_school_proximity_utility`; use `model.cached_avg_bus_frequency` |
| Modify | `src/agents/decisions.jl` | Use `parcel.has_train_access` instead of `_has_train_access`; use `model.cached_avg_bus_frequency` |
| Modify | `src/world/economics.jl` | Use `parcel.distance_to_center_km` |
| Modify | `src/simulation/collectors.jl` | Use `parcel.distance_to_center_km` for sprawl |
| Modify | `src/UrbanGrowth.jl` | Include precompute.jl |
| Test | `test/runtests.jl` | Pre-computed values match runtime calculations |

---

## Phase 12D: Neighborhood Statistics Precomputation ✅

Four different functions each independently scan radius-4 (or radius-6)
neighborhoods every step:

1. `update_land_values!` (economics.jl:42-48) — radius 4, sums population
2. `update_development_pressure!` (land_dynamics.jl:35-41) — radius 4, sums population
3. `compute_satisfaction` (resident.jl:140-148) — radius 4, sums green + service fracs
4. `update_business!` (business.jl:19-24) — radius 6, sums population

### Approach: single-pass neighborhood statistics

Compute **once per model step** and store on each parcel:

```julia
# New fields on LandParcel
nearby_population::Int          # sum of population in radius-4 (200m)
nearby_green_frac::Float64      # avg PARK+FARMLAND fraction in radius-4
nearby_service_frac::Float64    # avg SHOP fraction in radius-4
nearby_population_r6::Int       # sum of population in radius-6 (300m, for business)
```

New function `update_neighborhood_stats!(grid)` does a single double-nested loop
over the grid, computing all four values per cell in one pass. Called once at the
start of `urban_model_step!`.

Then `update_land_values!`, `update_development_pressure!`, `compute_satisfaction`,
and `update_business!` read from the pre-computed fields instead of scanning.

### Performance impact

Grid is ~200×200 = 40k cells. Radius-4 neighborhood = 81 cells.
- **Before**: 4 separate passes × 40k × 81 = ~13M lookups/step
- **After**: 1 pass × 40k × 81 = ~3.2M lookups/step (saves ~75%)

Business uses radius-6 (169 cells), so we do a second accumulation at that
radius in the same pass — two running sums, one inner loop.

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/land.jl` | Add 4 neighborhood fields to LandParcel |
| Create | `src/world/neighborhood.jl` | `update_neighborhood_stats!(grid)` |
| Modify | `src/simulation/step_functions.jl` | Call `update_neighborhood_stats!` at start of model step |
| Modify | `src/world/economics.jl` | Read `parcel.nearby_population` instead of scanning |
| Modify | `src/world/land_dynamics.jl` | Read `parcel.nearby_population` instead of scanning |
| Modify | `src/agents/resident.jl` | Read `parcel.nearby_green_frac` / `nearby_service_frac` |
| Modify | `src/agents/business.jl` | Read `parcel.nearby_population_r6` instead of scanning |
| Modify | `src/UrbanGrowth.jl` | Include neighborhood.jl |
| Test | `test/runtests.jl` | Pre-computed stats match hand-calculated values |

---

## Phase 12E: Conditional Cell Cache Rebuild ✅

`rebuild_cell_caches!` in `step_functions.jl:113` is called unconditionally
every model step, scanning all ~40k cells to rebuild `residential_cells` and
`work_cells` vectors. This is wasteful when no land transitions occurred
(which is most steps — transitions only happen when parcels exceed the
development pressure threshold).

### Fix

Make `apply_land_transitions!` return the transition count. Only rebuild caches
when transitions > 0.

```julia
function apply_land_transitions!(grid, cfg) -> Int
    # ... existing logic ...
    return length(transitions)
end

# In urban_model_step!:
n_transitions = apply_land_transitions!(grid, cfg)
if n_transitions > 0
    rebuild_cell_caches!(model)
end
```

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/world/land_dynamics.jl` | Return `length(transitions)` from `apply_land_transitions!` |
| Modify | `src/simulation/step_functions.jl` | Conditional rebuild based on return value |
| Test | `test/runtests.jl` | Verify return value; caches unchanged when no transitions |

---

## Phase 12F: Bidirectional Land Transitions ✅

Currently land only transitions FARMLAND/VACANT → RESIDENTIAL/SHOP. Real urban
dynamics include decline. This makes the model capable of showing vacancy and
decay, not just growth.

### New transition rules

**Commercial vacancy:** SHOP → VACANT
- Trigger: no business agents in the cell AND low nearby population (< 5 in
  radius-4) for sustained period
- Track `vacancy_quarters::Int` on LandParcel — increment when conditions met,
  reset when violated
- Transition when `vacancy_quarters >= 8` (2 years of decline)
- Blend: 70% VACANT + 30% existing mix (buildings don't disappear instantly)
- Source: Mallach, A. (2018). *The Empty House Next Door.* Lincoln Institute
  of Land Policy. Commercial vacancy follows ~2-year lag after demand drops.

**Residential decline:** RESIDENTIAL → VACANT
- Trigger: population = 0 AND satisfaction was < 0.2 when last inhabited
  AND `vacancy_quarters >= 12` (3 years abandoned)
- Track `last_satisfaction::Float64` on LandParcel — updated when population
  changes from > 0 to 0
- Blend: 60% VACANT + 40% existing mix (slower decay than commercial)
- Source: Hollander, J.B. (2011). "Can a City Successfully Shrink?"
  *Journal of Urban Design* 16(1):1–11. Residential vacancy lags 3+ years
  after population loss in shrinking neighborhoods.

**Gentrification:** WORK → SHOP/RESIDENTIAL
- Trigger: WORK-dominant cells in inner ring (< 1.5 km from center) with
  land_value > 2× build_cost (it's more profitable to convert)
- Transition to SHOP if near existing shops, RESIDENTIAL otherwise
- Blend: 80/20 as existing
- Source: Lees, L. et al. (2008). *Gentrification.* Routledge.
  Industrial-to-residential conversion happens when land values exceed
  industrial use productivity.

### New LandParcel fields

```julia
vacancy_quarters::Int = 0          # consecutive quarters with no activity
last_satisfaction::Float64 = 0.5   # satisfaction when last depopulated
```

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/land.jl` | Add `vacancy_quarters`, `last_satisfaction` to LandParcel |
| Modify | `src/world/land_dynamics.jl` | Add decline rules to `apply_land_transitions!` |
| Modify | `src/agents/resident.jl` | Update `last_satisfaction` on depopulation in `maybe_relocate!` |
| Test | `test/runtests.jl` | Vacancy accumulation, decline transitions, gentrification triggers |

---

## Phase 12G: Typed Model State Struct ⏭️ (skipped — high risk, marginal benefit)

Model properties are stored as `Dict{Symbol, Any}` (model_init.jl:53-88).
Every access requires runtime dictionary lookup + type assertion. A proper
struct gives type stability (Julia's JIT can optimize), compile-time errors
for typos, and better IDE support.

### New struct

```julia
mutable struct UrbanModelState
    config::SimConfig
    zone_grid::Union{ZoneGrid, Nothing}
    transit::TransitSystem
    step_count::Int
    osm_graph_drive::Any          # LightOSM.OSMGraph
    osm_graph_walk::Any           # LightOSM.OSMGraph
    spatial_index::Any            # SpatialIndex or Nothing
    gpu_state::Any                # GPUGridState or Nothing
    map_features::MapFeatures
    residential_cells::Vector{Tuple{Int,Int}}
    work_cells::Vector{Tuple{Int,Int}}
    metrics_history::Dict{Symbol, Vector{Float64}}
    # New from Phase 12A/12C:
    ring_capacities::Vector{Float64}
    ring_congestion::Vector{Float64}
    cached_avg_bus_frequency::Float64
end
```

### Migration approach

Agents.jl `StandardABM` accepts `properties` as either a Dict or a named
tuple / struct — check Agents.jl 7.x API for the exact mechanism. If it
requires Dict, wrap with `getproperty`/`setproperty!` overrides. If it
accepts arbitrary types, use the struct directly.

The key constraint: all existing code accesses properties via `model.config`,
`model.zone_grid`, etc. — these must keep working. Agents.jl's property
forwarding should handle this.

### Implementation

| Action | File | Details |
|--------|------|---------|
| Create | `src/types/model_state.jl` | `UrbanModelState` struct definition |
| Modify | `src/simulation/model_init.jl` | Construct UrbanModelState instead of Dict |
| Modify | `src/UrbanGrowth.jl` | Include model_state.jl, export type |
| Test | `test/runtests.jl` | Model property access works; type stability check |

---

## Phase 12H: Deduplicate Bus Time Calculation ✅

`choose_commute_mode!` (decisions.jl:54-59) and `compute_commute_time`
(resident.jl:74-88) compute identical bus time calculations:
- Walk access: `2.0 * (0.3 / 5.0) * 60.0`
- Wait: `(960.0 / avg_freq) / 2.0`
- Ride: `(d_km / 25.0) * 60.0`

### Fix

Extract a shared helper:

```julia
function _compute_bus_time(d_km::Float64, avg_freq::Float64, cfg::SimConfig) -> Float64
    walk_time = 2.0 * (cfg.walk_to_stop_km / cfg.walk_speed_kmh) * 60.0
    wait_time = avg_freq > 0.0 ? (cfg.bus_operating_hours * 60.0 / avg_freq) / 2.0 : 30.0
    ride_time = (d_km / cfg.bus_ride_speed_kmh) * 60.0
    return walk_time + wait_time + ride_time
end
```

Both `choose_commute_mode!` and `compute_commute_time` call this helper.
Combined with Phase 12C's cached average bus frequency, this eliminates
both duplication and redundant computation.

### Implementation

| Action | File | Details |
|--------|------|---------|
| Create helper | `src/agents/resident.jl` | `_compute_bus_time(d_km, avg_freq, cfg)` |
| Modify | `src/agents/decisions.jl` | Call `_compute_bus_time` instead of inline calc |
| Modify | `src/agents/resident.jl` | Call `_compute_bus_time` in `compute_commute_time` |
| Test | `test/runtests.jl` | Bus time from helper matches expected formula |

---

## Phase 12I: Explicit dominant_use Tie-Breaking ✅

`dominant_use` (land.jl:67-77) breaks ties by enum order — if FARMLAND and
VACANT both have 0.5, FARMLAND wins (index 1 < index 6). This silent bias
could systematically skew development pressure calculations (FARMLAND gets
`zone_penalty = 0.1` while VACANT gets `0.0`).

### Fix

Add explicit tie-breaking with a priority order that reflects development
likelihood, and document it:

```julia
# Tie-breaking priority: when fractions are equal, prefer the use that
# most represents the cell's character. Order chosen so that "active" uses
# win over "inactive" ones:
# RESIDENTIAL > SHOP > WORK > PARK > FARMLAND > VACANT
const TIE_PRIORITY = (5, 1, 2, 3, 4, 6)  # index → priority (higher wins)
```

When two fractions are within `ε = 1e-10` of each other, the one with higher
priority wins. This makes RESIDENTIAL beat FARMLAND in a 50/50 mixed cell,
which better represents "this cell has been partially developed."

### Implementation

| Action | File | Details |
|--------|------|---------|
| Modify | `src/types/land.jl` | Add priority-based tie-breaking to `dominant_use` with docstring |
| Test | `test/runtests.jl` | Tie cases: equal fractions resolve by priority; clear winner unchanged |

---

## Phase 12 — Implementation Order (COMPLETE)

All sub-phases implemented except 12G (skipped). Tests: 63824 passing.

1. ✅ **12I** — dominant_use tie-breaking with TIE_PRIORITY constant
2. ✅ **12E** — apply_land_transitions! returns count, conditional rebuild
3. ✅ **12B** — ~15 config fields extracted from magic numbers with citations
4. ✅ **12H** — _compute_bus_time shared helper for resident.jl + decisions.jl
5. ✅ **12C** — precompute_static_fields! (distance_to_center, school, train)
6. ✅ **12D** — update_neighborhood_stats! (population, green, service, r6)
7. ⏭️ **12G** — skipped: touches ~20 files, Dict properties work correctly, GPU already active
8. ✅ **12F** — bidirectional transitions (SHOP→VACANT, RESIDENTIAL→VACANT, WORK→SHOP/RES)
9. ✅ **12A** — BPR congestion feedback (ring-based V/C, CongestionState, congestion_multiplier)

New files: `src/world/precompute.jl`, `src/world/neighborhood.jl`, `src/world/congestion.jl`

**Congestion verification note:** V/C ratios are ~0.0008 with default agent density (~1254 car agents).
This is physically realistic for a full road network but only produces material mode shift at higher
densities or with tuned `road_capacity_per_km`. The feedback loop is structurally correct.

---

## Phase 14: Route Optimizer Realism ✅

All sub-features (A-F) implemented. Tests: 74,440 passing.

### Feature A: Network-Based Walk Distances ✅
- [x] A1: Changed `WalkingShedMap` type from `Dict{Int, Set{…}}` to `Dict{Int, Dict{…, Float64}}`
- [x] A2: `compute_walk_shed()` stores min walk distance per cell (km)
- [x] A3: Updated all 14 consumer sites (Set → Dict iteration, membership → haskey)
- [x] A4: `transit_travel_time()` uses actual walk distances per origin/dest stop
- [x] A5: `_compute_bus_time()` accepts `walk_to_stop_km` kwarg, `_nearest_stop_walk_km()` helper
- [x] A6: `update_transit_scores!()` applies `exp(-walk_dist / 0.3)` distance decay

### Feature B: Ridership Feedback Loop ✅
- [x] B1: Added `TransitSystem.optimization_count` and `BusRoute.observed_ridership` fields
- [x] B2: `optimize_routes!()` captures boardings+alightings before MILP
- [x] B3: Coverage blending: α decays from 1.0 to 0.5 over cycles
- [x] B4: `observed_ridership` propagated to incumbent routes
- [x] B5: Config params: `ridership_blend_alpha_min`, `ridership_blend_decay`

### Feature C: Transfer Penalty in Coverage Scoring ✅
- [x] C1: `_compute_transfer_discounts()` — shared-stop fraction → discount
- [x] C2: Applied transfer discounts to coverage vector before MILP
- [x] C3: Config param: `transfer_coverage_discount = 0.6`

### Feature D: Demand-Responsive Frequency ✅
- [x] D1: Demand weights in MILP objective from observed ridership
- [x] D2: Config param: `demand_freq_weight = 0.001`

### Feature E: Route Extension/Truncation ✅
- [x] E1: Truncation: ≥2 consecutive dead-tail interior stops → trim
- [x] E2: Extension: scan 500m–1km beyond terminal for uncovered pop ≥ 20
- [x] E3: One structural mutation per route per cycle (`mutated_structure` flag)
- [x] E4: Cost recalculated after structural changes

### Feature F: Rich JSON Export ✅
- [x] F1: Route data with per-stop ridership + walking shed stats
- [x] F2: Optimizer diagnostics section
- [x] F3: Walking shed summary with distance band coverage
- [x] F4: Transit graph summary with transfer pairs
- [x] F5: Expanded config section with all transport parameters

### Files Modified
| File | Changes |
|------|---------|
| `src/transport/walking_shed.jl` | Type alias, distance storage |
| `src/types/transport.jl` | `observed_ridership`, `optimization_count` fields |
| `src/types/config.jl` | 4 new optimizer parameters |
| `src/transport/bus_optimizer.jl` | Distance decay, ridership blend, transfer discounts, demand weights, extension/truncation |
| `src/transport/bus_heuristic.jl` | Distance-weighted ridership, constructors |
| `src/transport/transit_graph.jl` | Real walk distances in transit_travel_time |
| `src/transport/route_analysis.jl` | Dict iteration + membership |
| `src/agents/resident.jl` | `_nearest_stop_walk_km`, `_compute_bus_time` kwarg |
| `src/export/export_maps.jl` | Dict iteration |
| `src/visualization/stop_inspector.jl` | Dict iteration |
| `src/export/export_data.jl` | Rich JSON export (F1-F5) |
| `test/runtests.jl` | Type check + constructor updates |

---

## Future — Agent Demographics + Dynamic Work Assignment

These are significant model extensions that would add realism but require
substantial rearchitecting of agent behavior. Deferred to a future iteration
when the core dynamics (congestion, bidirectional land use) are validated.

### Future F1: Agent Demographics (Household Types)

Currently all residents are identical except income. Adding a lifecycle
dimension would enable differentiated behavior:

```julia
@agent struct Resident(OSMAgent)
    # ... existing fields ...
    household_type::Symbol  # :single, :couple, :family, :elderly
end
```

**Behavioral differentiation:**
- `:family` — higher `w_school`, lower relocation rate (sticky), lower cycling
  preference (cargo logistics), higher income needed for satisfaction
- `:elderly` — zero cycling, lower income, higher `w_green`, zero `w_school`,
  very low relocation rate, value transit highly
- `:single` — higher cycling preference, more mobile (lower years_at_location
  threshold), lower rent sensitivity (smaller apartment)
- `:couple` — balanced, two incomes but may have different work zones

Currently `w_school` is a global config weight. With demographics, it becomes
per-agent: `w_school = household_type == :family ? 0.20 : 0.0`.

**Distribution source:** GUS (2020) *Demographic Yearbook of Poland*:
- Single-person: ~25% of households
- Couples without children: ~23%
- Families with children: ~37%
- Elderly (65+): ~15%

### Future F2: Dynamic Work Assignment

Residents can relocate home but never change jobs — `work_zone` is fixed at
creation. In a 20-year simulation this is unrealistic.

**Mechanism:**
- Annual job-change probability: ~5% (BLS 2023: median tenure 4.1 years,
  Polish GUS data similar at ~4.5 years)
- Trigger: low satisfaction OR business closure in current work zone
- New work zone selected via same gravity model used at init
- Recomputes commute distance and mode choice

**Impact:** Commute patterns would evolve organically as employment centers
shift. Combined with bidirectional land transitions (12F), this could model
suburbanization of employment (edge cities).

## Phase 15: Dynamic Budget, Agent Re-evaluation, Stability Gate, Car-Free Analysis

**Goal**: Answer whether a car-free rural society is achievable.

- [x] A1: Config — `bus_budget_base`, `bus_budget_per_capita`, `bus_budget_per_passenger`, `bus_budget_dynamic`, `mode_stability_threshold`
- [x] A2: `prev_commute_mode` field on Resident agent (tracks mode stability)
- [x] A3: All `add_agent!` calls include `prev_commute_mode = :none`
- [x] A4: `mode_stability` model property + `mode_stability`/`bus_budget_effective` metrics history
- [x] B1: `compute_dynamic_budget!(model)` — formula: base + per_capita × grid_pop + per_passenger × daily_ridership
- [x] B2: `choose_commute_mode!` saves `prev_commute_mode` before re-evaluating
- [x] B3: Stability gate in `urban_model_step!` — optimization only runs when mode stability ≥ threshold (0.6). Post-optimization re-evaluation resets counters and re-runs agent mode choice so boarding data reflects NEW routes.
- [x] B4: `collect_metrics!` tracks `mode_stability` and `bus_budget_effective`
- [x] C1: ENV var interface in `run_export.jl` — `BUS_BUDGET_BASE`, `BUS_BUDGET_PER_CAPITA`, `BUS_BUDGET_PER_PASSENGER`
- [x] E1: Tests — dynamic budget arithmetic, mode stability computation, prev_commute_mode tracking, metrics tracked (60,522 tests pass)
- [x] E2: `export_data.jl` — exports new config fields
- [x] D1: Enhanced `run_budget_sweep.jl` — `ENHANCED=1` adds zoom pass around knee + stability panel + threshold report
- [x] D2: New `run_carfree_analysis.jl` — Stage 1 (broad 30-run sweep) + Stage 2 (deep runs + policy packages) + JSON/MD/SVG output
- [x] D3: Makefile targets — `budget-analysis`, `carfree-analysis`

## Phase 15.5: Frame Rendering Polish + Route Merging

- [x] E: Growth rate 0.05→0.01 (2× real, 4% annual). Frame mode: override 0.05 + time_multiplier=10 (1 step ≈ 2.5y display)
- [x] A: Navy→yellow starlight palette (HSL sweep 225°→50°, sat 0.35→0.70, lum 0.20→0.65)
- [x] B: Base layer — 65% alpha boost (×1.65), two-pass outline rendering for primary/tertiary roads
- [x] C: Tiered bus stop markers (1/2-3/4+ routes as concentric circles, terminals=triangles, stations=squares)
- [x] D: Village labels with rolling EMA (α=0.3), skip zero-init, per-session cache with step-1 reset
- [x] F: Short route merging — `_merge_short_routes!()` absorbs ≤3-stop routes into longer neighbours
- [x] Tests: 60,522 pass
- [x] Code review: fixed prepend/append endpoint logic, JSON year consistency, EMA cache reset
