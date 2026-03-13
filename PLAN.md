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
