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
