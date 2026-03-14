<!-- Generated and maintained by Claude -->

# Urban Growth ABM v2 — Completed Phases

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

(Expanded Overpass query for sports, supermarkets, parks, pedestrian zones.
Base layer renderer with `:data` and `:route` styles.)

- [x] `src/world/feature_loader.jl`: sports/supermarket/park/pedestrian in query + parsing
- [x] `src/export/base_layer.jl`: `draw_base_layer!(ax, features; style)`

---

## Phase 11C: Raster Pipeline + Gaussian Smoothing

- [x] `src/export/raster_utils.jl`: `gaussian_smooth()`, `build_data_matrix()`, `_save_png()`
- [x] Tests: Gaussian smoothing + build_data_matrix tests; 46,030 pass

---

## Phase 11D: Existing Map Rework

- [x] Population density: Gaussian-smoothed (σ=3), YlOrRd, quantile normalization
- [x] Land value: log-scaled + smoothed (σ=2), inferno
- [x] Accessibility: split into transit proximity + functional accessibility maps
- [x] Stop catchment: ridership-sized markers, route lines
- [x] Transport map: A3 polish, new base layer features
- [x] All maps use base layer for geographic context

---

## Phase 11E: New Maps

- [x] Transit vs car comparison map (time ratio, RdYlGn)
- [x] Commute flow corridors (top-N OD pairs, gradient lines)
- [x] Land use change map (diverging RdBu, initial vs current)
- [x] Energy intensity map (per-capita kWh, YlOrRd)
- [x] Satisfaction heatmap (RdYlGn)
- [x] `initial_land_mixes` stored at model init for change tracking

---

## Phase 11F: Tests + Verification

- [x] Gaussian smoothing: identity, conservation, uniform, peak reduction, symmetry, edge handling
- [x] build_data_matrix: correct dimensions, smoothing reduces peaks
- [x] Polygon validation: unclosed → closed, degenerate → rejected
- [x] Generalized cost parameters in config
- [x] initial_land_mixes stored and matches grid at t=0
- [x] All 45,042 tests pass

---

## Phase 12A: Congestion Feedback Loop ✅

Ring-based BPR volume-delay function. 4 concentric rings (0-1, 1-3, 3-5, 5+ km).
`t_congested = t_free × (1 + α × (V/C)^β)` with α=0.15, β=4.0 (BPR 1964, HCM 2016).

New files: `src/world/congestion.jl`

---

## Phase 12B: Extract Magic Numbers to SimConfig ✅

~15 transport/simulation constants extracted with scientific citations:
walk_speed_kmh, car_speed_kmh, bus_ride_speed_kmh, walk_max_min,
walk_to_stop_km, bus_operating_hours, walk_to_train_min, train_wait_min,
train_access_km, commute_misery_min, school_max_km, growth_rate_per_step,
car_parking_min, bpr_alpha, bpr_beta, road_capacity_veh_hr, congestion_rings_km.

---

## Phase 12C: Pre-compute Static Spatial Data ✅

New file: `src/world/precompute.jl`
- `distance_to_center_km` on LandParcel (saves ~40k haversine/step)
- `school_proximity` on LandParcel (saves iterating all school features/agent/step)
- `has_train_access` on LandParcel (saves iterating all station features/agent/step)
- Cached average bus frequency per step

---

## Phase 12D: Neighborhood Statistics Precomputation ✅

New file: `src/world/neighborhood.jl`
- `update_neighborhood_stats!(grid)`: single-pass radius-4/6 scan
- Stores `nearby_population`, `nearby_green_frac`, `nearby_service_frac`, `nearby_population_r6`
- Reduces 4 independent scans to 1 (saves ~75% of neighborhood lookups)

---

## Phase 12E: Conditional Cell Cache Rebuild ✅

`apply_land_transitions!` returns transition count; caches only rebuilt when > 0.

---

## Phase 12F: Bidirectional Land Transitions ✅

- SHOP → VACANT (vacancy_quarters >= 8, no business + low nearby pop)
- RESIDENTIAL → VACANT (vacancy_quarters >= 12, pop=0, last_satisfaction < 0.2)
- WORK → SHOP/RESIDENTIAL (gentrification: inner ring + land_value > 2× build_cost)
- New LandParcel fields: `vacancy_quarters`, `last_satisfaction`

---

## Phase 12G: Typed Model State Struct ⏭️ (skipped)

High risk, marginal benefit. Dict properties work correctly, GPU already active.
Touches ~20 files for moderate type-stability gains.

---

## Phase 12H: Deduplicate Bus Time Calculation ✅

Shared `_compute_bus_time(d_km, avg_freq, cfg)` helper used by both
`choose_commute_mode!` and `compute_commute_time`.

---

## Phase 12I: Explicit dominant_use Tie-Breaking ✅

TIE_PRIORITY constant: RESIDENTIAL > SHOP > WORK > PARK > FARMLAND > VACANT.
Documented priority-based tie-breaking when fractions are within ε=1e-10.

---

## Phase 12 — Summary

All sub-phases implemented except 12G (skipped). Tests: 63,824 passing.

---

## Phase 14: Route Optimizer Realism ✅

All sub-features (A-F) implemented. Tests: 74,440 passing.

### Feature A: Network-Based Walk Distances ✅
- [x] `WalkingShedMap` stores min walk distance per cell (km)
- [x] `transit_travel_time()` uses actual walk distances
- [x] `update_transit_scores!()` applies distance decay

### Feature B: Ridership Feedback Loop ✅
- [x] `optimization_count`, `observed_ridership` fields
- [x] Coverage blending: α decays from 1.0 to 0.5 over cycles

### Feature C: Transfer Penalty in Coverage Scoring ✅
- [x] `_compute_transfer_discounts()` — shared-stop fraction → discount

### Feature D: Demand-Responsive Frequency ✅
- [x] Demand weights in MILP objective from observed ridership

### Feature E: Route Extension/Truncation ✅
- [x] Truncation: dead-tail trimming; Extension: uncovered pop scanning
- [x] One structural mutation per route per cycle

### Feature F: Rich JSON Export ✅
- [x] Per-stop ridership, walking shed stats, optimizer diagnostics

---

## Phase 15: Dynamic Budget, Agent Re-evaluation, Stability Gate, Car-Free Analysis ✅

- [x] Dynamic budget: base + per_capita × pop + per_passenger × ridership
- [x] `prev_commute_mode` tracking for mode stability
- [x] Stability gate: optimization only when stability ≥ 0.6
- [x] Post-optimization re-evaluation with counter reset
- [x] Budget sweep script + car-free analysis script
- [x] Tests: 60,522 pass

---

## Phase 15.5: Frame Rendering Polish + Route Merging ✅

- [x] Growth rate 0.05→0.01 (4% annual). Frame mode: override + time_multiplier=10
- [x] Navy→yellow starlight palette (HSL sweep 225°→50°)
- [x] Base layer alpha boost, two-pass outline rendering
- [x] Tiered bus stop markers (concentric circles, terminals=triangles, stations=squares)
- [x] Village labels with rolling EMA (α=0.3)
- [x] Short route merging — `_merge_short_routes!()` absorbs ≤3-stop routes
- [x] Tests: 60,522 pass

---

## Agent Performance: Precomputed Transit + Weight-Capped Agents + Caching ✅

**Goal:** Reduce per-step time from ~390s to <0.5s at scale.

### Part 1: Precompute All-Pairs Transit Time Matrix ✅
- [x] `precompute_transit_matrix!(model)` — Dijkstra from every stop, dense matrices
- [x] `transit_travel_time` uses O(1) matrix lookups

### Part 2: Cache Per-Step Constants ✅
- [x] Cached `_average_peak_frequency`, `_nearest_stop_walk_km`, stop lookup Dict
- [x] `_rebuild_step_caches!` rebuilds all after route changes

### Part 3: Cap Agents with Weights ✅
- [x] `weight::Float64` field, `max_agents` config, weight-aware metrics

### Part 5: Additional Optimizations ✅
- [x] Skip re-evaluation when routes unchanged
- [x] Threaded walking shed computation
- [x] SSSP LRU cache

### Results (MAX_AGENTS=1000, FRAMES=1)
| Step type | Before | After |
|-----------|--------|-------|
| Normal step | ~390s | **84-123ms** (~4000× faster) |
| Route optimization (routes unchanged) | ~390s | **500-1600ms** |
| Route optimization (routes changed) | ~390s | **700-1880ms** |

---

## Future — Agent Demographics + Dynamic Work Assignment

Deferred to a future iteration. See PLAN.md for details.
