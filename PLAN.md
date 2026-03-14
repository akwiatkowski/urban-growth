<!-- Generated and maintained by Claude -->
<!-- Completed phases moved to DONE.md -->

# Urban Growth ABM v2 — Active Plan

## Unified Runner (Completed)

5 scripts consolidated into `scripts/run.jl` → dispatches to `scripts/tasks/{export,sweep,carfree,dashboard,compare}.jl`.
Task determined by `task` field in scenario YAML or inferred from config directory name.
All config YAMLs updated with `task` field. Makefile simplified to single `run` target.

## Phase 16: Settlement Model & Growth-Transport Decoupling (Completed: 16A-16E, 16G-16H)

### Implemented
- **16A**: SimConfig fields (capacity, settlement weights, transport_mode, density comfort)
- **16B**: `src/world/settlement.jl` — pure settlement functions (capacity, eligibility, weights)
- **16C**: Step integration — settlement caching, weighted growth, transport gating
- **16D**: Capacity on new land transitions
- **16E**: Model init — capacity initialization, capacity-aware placement, model properties
- **16G**: Unit tests (compute_cell_capacity, settlement_weights, park-density, capacity growth, school distance, config defaults, Symbol conversion, eligible cells, integration)
- **16H**: Metrics (capacity_utilization, eligible_cells)
- **apply_overrides! fix**: Symbol conversion (`convert(Symbol, "growth")` → `Symbol(value)`)

### Deferred
- **16F**: Growth-only task type (`transport_mode: growth` scenario YAML + export_growth_frame.jl)
- **16I**: README updates

## Context

The current growth algorithm places new residents **uniformly at random** among residential cells
(`step_functions.jl:247`). This produces unrealistic spatially uniform growth — a remote farmhouse cell
and a town-center apartment are equally likely targets. Real Polish peri-urban growth follows roads,
clusters near services and transit stops, and respects building capacity (Mantey & Sudra 2020,
"Urbanization Chaos of Suburban Small Cities in Poland", Land 9(11):461).

Additionally, the transport subsystem (MILP optimizer, walking sheds, transit graph) is tightly embedded
in the model step loop. Decoupling enables fast growth-only simulation for exploring settlement patterns
without the expensive transport overhead.

**Goals:**
1. Decouple growth from transport so `make growth` runs fast with frozen transit
2. Replace random placement with a weighted settlement model grounded in Polish urban economics
3. Add cell capacity limits derived from OSM building stock
4. Make the settlement module a pure function of grid state — fully testable with synthetic grids
5. Improve relocation to use the same attractiveness weights

**Research basis:**
- Capacity: GUS 2021 avg dwelling space 29 m²/person, ~35 m² gross
- Park-density trade-off: McCord et al. (2014) — apartments near parks +42-49% premium, detached houses no effect
- Warsaw green premium: Cellmer et al. (2018) — +2.8-3.1% within 100m
- School distance: 2023 Polish spatial planning reform — 1500m (cities >100k) / 3000m (others) for new development
- Service proximity: Polish urbanistic norms — shop <500m comfortable, bus stop <400m comfortable
- Income sorting: middle-income families drive Polish suburbanization (Annals of Regional Science, 2023)
- Ribbon development along roads: dominant Polish peri-urban growth pattern

---

## Phase 16A: Config & Struct Changes

### A1. `src/types/config.jl` — new fields

After `max_agents` (line 197):

```julia
# ── Settlement model (Phase 16) ─────────────────────────────────────────
#
# Capacity: derived from OSM building_area_m2 / area_per_person.
# Fallback by distance when building data missing.
# Source: GUS 2021 — average dwelling space 29 m²/person, ~35 m² gross
#   with corridors, walls, common areas.
area_per_person_m2::Float64 = 35.0
default_capacity_center::Int = 15     # multi-family, <1 km from center
default_capacity_middle::Int = 8      # mixed housing, 1-3 km
default_capacity_outer::Int = 4       # detached houses, >3 km
min_capacity::Int = 1                 # absolute minimum for any residential cell

# Capacity growth: when a cell is >80% full AND has high development pressure,
# capacity increases by this fraction per step. Represents infill, extensions,
# or conversion from single-family to semi-detached. Much slower than spreading
# to adjacent cells (which happens via land transitions).
# Source: Polish housing boom areas ~15-20% annual new construction rate;
#   0.05/step = 20%/year at 4 steps/year.
capacity_growth_rate::Float64 = 0.05
capacity_growth_occupancy::Float64 = 0.8   # occupancy ratio triggering growth

# Settlement attractiveness weights
# (separate from satisfaction weights — settlement is about WHERE to move,
#  satisfaction is about HOW HAPPY you are after moving)
settle_w_service::Float64 = 0.20     # nearby_service_frac (shops, amenities)
settle_w_transit::Float64 = 0.15     # transit_score × ridership quality
settle_w_green::Float64 = 0.10       # nearby_green_frac (parks, farmland)
settle_w_center::Float64 = 0.15      # 1/(1+d_center) — centrality preference
settle_w_road::Float64 = 0.10        # road access (nearest_node > 0)
settle_w_crowd::Float64 = 0.20       # -(pop/capacity)² — crowding aversion
settle_w_price::Float64 = 0.10       # -(land_value/median) — price pressure

# Park-density interaction: reduce crowding penalty when nearby green space
# is above threshold. Models empirical finding that park proximity makes
# dense housing tolerable (McCord et al. 2014, Belfast).
# At green_frac ≥ green_crowd_threshold, penalty reduced by green_crowd_relief (30%).
green_crowd_threshold::Float64 = 0.2
green_crowd_relief::Float64 = 0.3

# Settlement sharpness: w(cell) = max(ε, A(cell))^β
# β=1 → linear, β=2 → quadratic (strong preference for best cells)
settlement_beta::Float64 = 2.0

# School distance hard constraint (2023 Polish spatial planning reform).
# Cells with school_proximity == 0.0 (beyond school_max_km, default 3km)
# are excluded from settlement.
# Source: Act of 7 July 2023, Art. 13m — gminne standardy urbanistyczne.
enforce_school_distance::Bool = true

# Transit ridership reference for quality scaling.
# transit_quality = transit_score × (0.3 + 0.7 × clamp(boardings/reference, 0, 1))
# At reference boarding count, transit quality = transit_score (full value).
transit_ridership_reference::Float64 = 50.0

# Transport mode: controls how much transport infrastructure participates
# :full   — MILP optimizer, walking sheds, transit graph (default, current behavior)
# :growth — routes bootstrapped once at init, then frozen for all subsequent steps
transport_mode::Symbol = :full
```

### A2. `src/types/land.jl` — add capacity to LandParcel

Add after `building_area_m2` (line 137):

```julia
capacity::Int                     # max population this cell can hold
```

Update both `LandParcel` constructors to include `capacity = 0`.

### A3. `src/types/agents.jl` — no changes needed

`Resident` already has `income`, `home_zone`, `satisfaction`, `prev_commute_mode`, `weight`.

---

## Phase 16B: Settlement Module (new file)

### B1. Create `src/world/settlement.jl`

A self-contained module with **pure functions** — no model dependency, fully testable with synthetic grids.

#### `compute_cell_capacity(parcel, cfg) -> Int`

```julia
function compute_cell_capacity(parcel::LandParcel, cfg::SimConfig)
    has_use(parcel.land_mix, RESIDENTIAL) || return 0

    if parcel.building_area_m2 > 0.0
        return max(cfg.min_capacity, floor(Int, parcel.building_area_m2 / cfg.area_per_person_m2))
    end

    # Fallback for cells without OSM building data
    d = parcel.distance_to_center_km
    if d < 1.0
        return cfg.default_capacity_center
    elseif d < 3.0
        return cfg.default_capacity_middle
    else
        return cfg.default_capacity_outer
    end
end
```

#### `initialize_capacities!(grid, cfg)`

Called once at model init. Sets `parcel.capacity` for all cells.

#### `update_capacities!(grid, cfg)`

Called once per step. Grows capacity on near-full cells with high development pressure:

```julia
function update_capacities!(grid::ZoneGrid, cfg::SimConfig)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        parcel.capacity == 0 && continue
        occupancy = parcel.population / parcel.capacity
        if occupancy >= cfg.capacity_growth_occupancy && parcel.development_pressure > cfg.dev_threshold
            added = max(1, floor(Int, parcel.capacity * cfg.capacity_growth_rate))
            parcel.capacity += added
        end
    end
end
```

#### `compute_settlement_weights(grid, cfg, eligible, median_price, max_boardings) -> Vector{Float64}`

Pure function. Takes eligible cells list + grid state, returns probability weights.

```julia
function compute_settlement_weights(grid::ZoneGrid, cfg::SimConfig,
                                     eligible::Vector{Tuple{Int,Int}},
                                     median_price::Float64,
                                     max_boardings::Float64)
    n = length(eligible)
    weights = Vector{Float64}(undef, n)

    for i in 1:n
        r, c = eligible[i]
        p = grid.parcels[r, c]
        occ = p.population / max(1, p.capacity)

        # ── Attractors ──
        service = p.nearby_service_frac
        transit = _transit_quality(p, max_boardings, cfg)
        green = p.nearby_green_frac
        center = 1.0 / (1.0 + p.distance_to_center_km)
        road = p.nearest_node > 0 ? 1.0 : 0.3

        # ── Deterrents ──
        # Park-density interaction: green space softens crowding penalty
        crowd_mod = 1.0 - cfg.green_crowd_relief * clamp(green / cfg.green_crowd_threshold, 0.0, 1.0)
        crowd = occ^2 * crowd_mod
        price = median_price > 0.0 ? p.land_value / median_price : 0.0

        A = cfg.settle_w_service * service +
            cfg.settle_w_transit * transit +
            cfg.settle_w_green * green +
            cfg.settle_w_center * center +
            cfg.settle_w_road * road -
            cfg.settle_w_crowd * crowd -
            cfg.settle_w_price * price

        weights[i] = max(1e-8, A)^cfg.settlement_beta
    end

    return weights
end
```

#### `_transit_quality(parcel, max_boardings, cfg) -> Float64`

```julia
function _transit_quality(parcel::LandParcel, max_boardings::Float64, cfg::SimConfig)
    parcel.transit_score == 0.0 && return 0.0
    # Ridership factor: clamp nearby boardings relative to reference
    ridership_factor = max_boardings > 0.0 ?
        clamp(max_boardings / cfg.transit_ridership_reference, 0.0, 1.0) : 0.0
    return parcel.transit_score * (0.3 + 0.7 * ridership_factor)
end
```

Note: `max_boardings` here is the maximum daily boardings across all stops,
used for normalization. In practice, we'll pass in a stop-level lookup or
just use `transit_score` as the quality signal since it already encodes
frequency weighting. The ridership factor adds the "people actually use this stop"
signal on top.

#### `compute_eligible_cells(grid, cfg) -> Vector{Tuple{Int,Int}}`

Residential cells with remaining capacity, not excluded by school constraint:

```julia
function compute_eligible_cells(grid::ZoneGrid, cfg::SimConfig)
    eligible = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        p.capacity == 0 && continue
        p.population >= p.capacity && continue
        # 2023 reform: exclude cells beyond school_max_km
        cfg.enforce_school_distance && p.school_proximity == 0.0 && continue
        push!(eligible, (r, c))
    end
    return eligible
end
```

#### `apply_income_modulation!(weights, eligible, grid, income, median_income, median_price)`

Adjusts weights for a specific agent's income level:
- Price sensitivity: `median_income / income` (poor → more sensitive)
- Service bonus: `1 + 0.3 × income / max_income` (rich value services more)

This is applied per-agent on a **copy** of the cached weights, not mutating the original.

---

## Phase 16C: Integrate Settlement into Step Functions

### C1. `src/simulation/step_functions.jl` — replace random placement

Replace lines 244-265 (the `for _ in 1:growth_per_step` loop) with weighted settlement:

```julia
# Compute settlement weights (cached for this step)
eligible = compute_eligible_cells(grid, cfg)
if !isempty(eligible)
    median_price = _median_land_value(grid, eligible)
    max_board = _max_stop_boardings(model)
    base_weights = compute_settlement_weights(grid, cfg, eligible, median_price, max_board)
    median_income = 5000.0  # midpoint of 2500-7500 range

    for _ in 1:growth_per_step
        income = 2500.0 + 5000.0 * rand(rng)

        # Apply income modulation to a copy of base weights
        w = _income_adjusted_weights(base_weights, eligible, grid, income, median_income, median_price, cfg)

        # Sample home zone from weighted distribution
        home_idx = sample_weighted(rng, w)
        home = eligible[home_idx]

        # Gravity-weighted work zone (reuse existing function)
        home_parcel = grid.parcels[home...]
        work = _gravity_sample_work(rng, home_parcel, work_zones, work_attraction, grid)

        pos = random_position(model)
        agent = add_agent!(pos, Resident, model;
            income = income,
            home_zone = home,
            work_zone = work,
            satisfaction = 0.5,
            commute_mode = :car,
            commute_time = 30.0,
            years_at_location = 0,
            cached_commute_km = 0.0,
            prev_commute_mode = :none,
            weight = 1.0
        )
        compute_commute_distance!(model, agent)
        grid.parcels[home...].population += 1

        # Remove from eligible if at capacity
        if grid.parcels[home...].population >= grid.parcels[home...].capacity
            deleteat!(eligible, home_idx)
            deleteat!(base_weights, home_idx)
            isempty(eligible) && break
        end
    end
end
```

Precompute work zone attractions once before the loop (same as `place_residents!` does at init).

### C2. `src/simulation/step_functions.jl` — add capacity update

After `apply_land_transitions!` and before growth, add:

```julia
# Update cell capacities (infill growth on near-full cells)
update_capacities!(grid, cfg)
```

### C3. `src/simulation/step_functions.jl` — gate transport block

Wrap the optimization block (lines 148-201) with transport mode check:

```julia
if cfg.transport_mode == :full
    # [existing mode stability + optimization + walking sheds + transit graph + re-evaluation block]
end
```

When `transport_mode == :growth`, the entire block is skipped. Routes exist (from init bootstrap)
but don't evolve. Mode choice still runs in agent steps using the frozen transit data
(precomputed transit matrix gives O(1) lookups).

### C4. `src/simulation/step_functions.jl` — weight-based growth at agent cap

When `max_agents` is active (lines 215-230), distribute weight growth proportionally
to cell attractiveness instead of uniformly:

```julia
if cfg.max_agents > 0 && n_residents >= cfg.max_agents
    eligible = compute_eligible_cells(grid, cfg)
    if !isempty(eligible)
        median_price = _median_land_value(grid, eligible)
        max_board = _max_stop_boardings(model)
        weights = compute_settlement_weights(grid, cfg, eligible, median_price, max_board)
        total_w = sum(weights)
        total_w == 0.0 && (total_w = 1.0)

        # Distribute growth weight proportionally to attractiveness
        total_new_pop = round(Int, sum(a.weight for a in allagents(model) if a isa Resident) * cfg.growth_rate_per_step)
        for (i, (r, c)) in enumerate(eligible)
            share = weights[i] / total_w
            delta = round(Int, total_new_pop * share)
            delta > 0 && (grid.parcels[r, c].population += delta)
        end
    end
    # Still increase agent weights uniformly (they represent the population)
    growth_factor = 1.0 + cfg.growth_rate_per_step
    for agent in allagents(model)
        agent isa Resident || continue
        agent.weight *= growth_factor
    end
end
```

### C5. `src/agents/resident.jl` — add crowding to satisfaction

After service_access (line 186), add density comfort:

```julia
# Density comfort: satisfaction drops as cell approaches capacity
density_comfort = 1.0
if home.capacity > 0
    occ = home.population / home.capacity
    # Park proximity softens density penalty (McCord et al. 2014)
    crowd_mod = 1.0 - cfg.green_crowd_relief * clamp(green_access / cfg.green_crowd_threshold, 0.0, 1.0)
    density_comfort = max(0.0, 1.0 - occ * crowd_mod)
end
```

Add `w_density::Float64 = 0.10` to SimConfig (satisfaction weight for density comfort).
Include in the weighted sum:
```julia
w_total = cfg.w_commute + cfg.w_rent + cfg.w_green + cfg.w_service + cfg.w_school + cfg.w_density
```

### C6. `src/agents/resident.jl` — improve relocation

Replace the 10-random-sample approach in `maybe_relocate!` with settlement-weight-based search:

```julia
function maybe_relocate!(model, agent::Resident)
    cfg = model.config
    agent.satisfaction > cfg.satisfaction_threshold && return
    agent.years_at_location < 2 && return
    rand() > cfg.relocation_rate && return

    # Use cached settlement weights (computed once per step in model step)
    eligible = model.settlement_eligible
    isempty(eligible) && return
    weights = copy(model.settlement_weights)

    # Add work proximity bonus (agent-specific)
    grid = model.zone_grid
    work_parcel = grid.parcels[agent.work_zone...]
    for (i, (r, c)) in enumerate(eligible)
        p = grid.parcels[r, c]
        d_work = haversine_km(p.center_lat, p.center_lon,
                              work_parcel.center_lat, work_parcel.center_lon)
        # Boost cells closer to work, dampen far ones
        work_factor = 1.0 / (1.0 + d_work)
        weights[i] *= (1.0 + work_factor)
    end

    # Sample a candidate
    total_w = sum(weights)
    total_w == 0.0 && return
    weights ./= total_w
    idx = sample_weighted(abmrng(model), weights)
    best_zone = eligible[idx]

    if best_zone != agent.home_zone
        old_zone = agent.home_zone
        grid.parcels[old_zone...].population -= 1
        grid.parcels[best_zone...].population += 1
        agent.home_zone = best_zone
        agent.years_at_location = 0
        compute_commute_distance!(model, agent)
        new_node = grid.parcels[best_zone...].nearest_node
        if new_node > 0
            move_agent!(agent, OSM.nearest_road(new_node, model), model)
        end
    end
end
```

### C7. Cache settlement data on model

Add to model properties in `model_init.jl`:

```julia
:settlement_eligible => Tuple{Int,Int}[],   # cells with remaining capacity
:settlement_weights => Float64[],            # cached attractiveness weights
```

Compute at start of each model step (after neighborhood stats, land values, and capacity update):

```julia
model.settlement_eligible = compute_eligible_cells(grid, cfg)
if !isempty(model.settlement_eligible)
    median_price = _median_land_value(grid, model.settlement_eligible)
    max_board = _max_stop_boardings(model)
    model.settlement_weights = compute_settlement_weights(
        grid, cfg, model.settlement_eligible, median_price, max_board)
else
    model.settlement_weights = Float64[]
end
```

---

## Phase 16D: Land Transitions — Set Capacity on New Cells

### D1. `src/world/land_dynamics.jl` — assign capacity after transitions

In `apply_land_transitions!`, after setting `parcel.land_mix` (line 167):

```julia
# New RESIDENTIAL cells get initial capacity (single house scale)
if new_use == RESIDENTIAL || new_use == SHOP
    parcel.capacity = compute_cell_capacity(parcel, cfg)
    # Minimum for newly transitioned land: one household
    parcel.capacity = max(cfg.min_capacity, parcel.capacity)
end
```

This needs `cfg` passed to `apply_land_transitions!` — it already receives it.

---

## Phase 16E: Model Init Changes

### E1. `src/simulation/model_init.jl` — compute initial capacities

After `precompute_static_fields!` and before `place_residents!`:

```julia
# Compute cell capacities from building stock
initialize_capacities!(grid, cfg)
@info "Capacities initialized" total_capacity=sum(p.capacity for p in grid.parcels)
```

### E2. `src/simulation/model_init.jl` — transport mode gating at init

The initial route optimization (`optimize_routes!`, walking sheds, transit graph)
always runs — both `:full` and `:growth` modes get an initial route set.
The difference is only in subsequent steps (`:growth` freezes routes).

No changes needed here — init is the same for both modes.

### E3. `src/simulation/model_init.jl` — use weighted placement at init

Replace the uniform sampling in `place_residents!` with the settlement model.
Currently lines 279-303 use population/centrality weights — these are decent
but don't consider capacity. Enhance to use `compute_settlement_weights` and
respect capacity limits. Keep the gravity work model unchanged.

### E4. Cache new model properties

Add to the properties dict:

```julia
:settlement_eligible => Tuple{Int,Int}[],
:settlement_weights => Float64[],
```

---

## Phase 16F: Growth-Only Script & Makefile

### F1. Create `scripts/run_growth.jl`

Similar to `run_export.jl` but:
- Sets `cfg.transport_mode = :growth` (routes bootstrap once, then frozen)
- Supports `FRAMES=1` for per-step animation (population + land use overlay)
- Supports `TRANSPORT=none` for fully transport-free baseline
- Frame rendering: OSM base map + land use colors + population density heatmap + year counter
  (no bus routes, no stop markers)
- Logs growth-specific metrics: population, sprawl, land transitions, capacity utilization

```julia
# Parse env
transport_str = lowercase(get(ENV, "TRANSPORT", "growth"))
cfg.transport_mode = transport_str == "none" ? :none : :growth
```

When `transport_mode == :none`:
- Skip `optimize_routes!`, walking sheds, transit graph at init too
- All transit_score = 0.0
- All agents default to :car
- Skip walk network download

### F2. Create `src/export/export_growth_frame.jl`

Simplified frame renderer for growth animation:
- OSM base map (roads, water, forests — reuse existing `road_rendering.jl`, `geo_features.jl`)
- Land use overlay (color-coded LandMix — reuse `land_overlay.jl`)
- Population density heatmap (Gaussian-smoothed, reuse `raster_utils.jl`)
- Year counter + population counter text overlay
- No bus routes, no stop markers, no transit network
- Reuse `Figure` across frames, update `Observable`s for performance

### F3. `Makefile` — new targets

```makefile
# Growth-only simulation (routes bootstrapped once, then frozen)
growth:
	mise exec -- julia --project=. scripts/run_growth.jl

# Growth-only with animation frames → MP4
%-growth:
	LOCATION=$* mise exec -- julia --project=. scripts/run_growth.jl

# Growth without any transport (pure car baseline)
growth-none:
	TRANSPORT=none mise exec -- julia --project=. scripts/run_growth.jl
```

---

## Phase 16G: Tests

### G1. Unit tests for `compute_cell_capacity`

```julia
@testset "Settlement: Cell Capacity" begin
    cfg = SimConfig()

    # Residential cell with known building area → area / 35 m²
    p = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p.building_area_m2 = 700.0
    @test compute_cell_capacity(p, cfg) == 20  # 700/35 = 20

    # Residential cell with no building data → distance-based fallback
    p2 = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p2.distance_to_center_km = 0.5
    @test compute_cell_capacity(p2, cfg) == cfg.default_capacity_center  # 15

    p3 = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p3.distance_to_center_km = 2.0
    @test compute_cell_capacity(p3, cfg) == cfg.default_capacity_middle  # 8

    p4 = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p4.distance_to_center_km = 4.0
    @test compute_cell_capacity(p4, cfg) == cfg.default_capacity_outer   # 4

    # Non-residential cell → 0
    p5 = LandParcel(FARMLAND, 52.0, 17.0)
    p5.building_area_m2 = 500.0
    @test compute_cell_capacity(p5, cfg) == 0

    # Minimum capacity enforced
    p6 = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p6.building_area_m2 = 10.0  # 10/35 = 0 → clamped to min_capacity
    @test compute_cell_capacity(p6, cfg) == cfg.min_capacity
end
```

### G2. Unit tests for `compute_settlement_weights`

```julia
@testset "Settlement: Attractiveness Weights" begin
    cfg = SimConfig()

    # Build a 5×5 synthetic grid
    parcels = Matrix{LandParcel}(undef, 5, 5)
    for r in 1:5, c in 1:5
        parcels[r, c] = LandParcel(RESIDENTIAL, 52.0 + r*0.001, 17.0 + c*0.001)
        parcels[r, c].capacity = 10
        parcels[r, c].nearest_node = 1  # all have road access
        parcels[r, c].distance_to_center_km = sqrt((r-3)^2 + (c-3)^2) * 0.5
    end
    grid = ZoneGrid(parcels, 5, 5, 51.999, 52.006, 16.999, 17.006, 50.0)

    eligible = [(r, c) for r in 1:5, c in 1:5]
    weights = compute_settlement_weights(grid, cfg, eligible, 10.0, 0.0)

    # All weights should be positive
    @test all(w -> w > 0, weights)

    # Center cell (3,3) should be most attractive (highest centrality, no crowd)
    center_idx = findfirst(==((3, 3)), eligible)
    @test weights[center_idx] == maximum(weights)

    # Full cell should have near-zero weight
    parcels[3, 3].population = 10  # at capacity
    weights2 = compute_settlement_weights(grid, cfg, eligible, 10.0, 0.0)
    @test weights2[center_idx] < weights[center_idx]  # much lower due to crowding

    # Cell with services should be more attractive
    parcels[2, 2].nearby_service_frac = 0.5
    weights3 = compute_settlement_weights(grid, cfg, eligible, 10.0, 0.0)
    idx_22 = findfirst(==((2, 2)), eligible)
    @test weights3[idx_22] > weights2[idx_22]

    # Cell with transit should be more attractive
    parcels[4, 4].transit_score = 0.8
    weights4 = compute_settlement_weights(grid, cfg, eligible, 10.0, 50.0)
    idx_44 = findfirst(==((4, 4)), eligible)
    @test weights4[idx_44] > weights3[idx_44]
end
```

### G3. Unit tests for school distance constraint

```julia
@testset "Settlement: School Distance Constraint" begin
    cfg = SimConfig(enforce_school_distance = true)

    parcels = Matrix{LandParcel}(undef, 3, 3)
    for r in 1:3, c in 1:3
        parcels[r, c] = LandParcel(RESIDENTIAL, 52.0, 17.0)
        parcels[r, c].capacity = 10
        parcels[r, c].school_proximity = 0.5  # within range
    end
    # One cell beyond school distance
    parcels[1, 1].school_proximity = 0.0  # >3km from school
    grid = ZoneGrid(parcels, 3, 3, 51.9, 52.1, 16.9, 17.1, 50.0)

    eligible = compute_eligible_cells(grid, cfg)
    @test (1, 1) ∉ eligible  # excluded by school constraint
    @test length(eligible) == 8

    # Disable constraint
    cfg2 = SimConfig(enforce_school_distance = false)
    eligible2 = compute_eligible_cells(grid, cfg2)
    @test (1, 1) ∈ eligible2
    @test length(eligible2) == 9
end
```

### G4. Unit tests for park-density interaction

```julia
@testset "Settlement: Park-Density Interaction" begin
    cfg = SimConfig()

    # Two cells at 80% occupancy, one near park, one not
    p_park = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p_park.capacity = 10; p_park.population = 8
    p_park.nearby_green_frac = 0.4  # near park
    p_park.nearest_node = 1; p_park.distance_to_center_km = 1.0

    p_no_park = LandParcel(RESIDENTIAL, 52.0, 17.0)
    p_no_park.capacity = 10; p_no_park.population = 8
    p_no_park.nearby_green_frac = 0.0  # no park
    p_no_park.nearest_node = 1; p_no_park.distance_to_center_km = 1.0

    parcels = reshape([p_park, p_no_park], 1, 2)
    grid = ZoneGrid(parcels, 1, 2, 51.9, 52.1, 16.9, 17.1, 50.0)

    eligible = [(1, 1), (1, 2)]
    weights = compute_settlement_weights(grid, cfg, eligible, 10.0, 0.0)

    # Cell near park should have less crowding penalty → higher weight
    @test weights[1] > weights[2]
end
```

### G5. Unit tests for capacity growth

```julia
@testset "Settlement: Capacity Growth" begin
    cfg = SimConfig()

    parcels = Matrix{LandParcel}(undef, 2, 2)
    for r in 1:2, c in 1:2
        parcels[r, c] = LandParcel(RESIDENTIAL, 52.0, 17.0)
        parcels[r, c].capacity = 10
    end
    grid = ZoneGrid(parcels, 2, 2, 51.9, 52.1, 16.9, 17.1, 50.0)

    # Cell at 90% occupancy with high dev pressure → capacity grows
    parcels[1, 1].population = 9
    parcels[1, 1].development_pressure = 0.7
    old_cap = parcels[1, 1].capacity

    update_capacities!(grid, cfg)
    @test parcels[1, 1].capacity > old_cap

    # Cell at 50% occupancy → no growth
    parcels[2, 2].population = 5
    parcels[2, 2].development_pressure = 0.8
    old_cap2 = parcels[2, 2].capacity
    update_capacities!(grid, cfg)
    @test parcels[2, 2].capacity == old_cap2
end
```

### G6. Integration test for settlement dynamics

```julia
@testset "Settlement: Growth Fills Center First" begin
    # Run 10 steps on real model, verify center cells fill before fringe
    cfg = SimConfig()
    cfg.growth_rate_per_step = 0.05  # accelerated for test
    cfg.transport_mode = :growth     # frozen routes
    model = initialize_model(; seed=42, cfg=cfg)

    grid = model.zone_grid
    center_r = grid.rows ÷ 2
    center_c = grid.cols ÷ 2

    # Run 10 steps
    for _ in 1:10
        Agents.step!(model, 1)
    end

    # Center cells should have higher population density than outer cells
    center_pop = sum(grid.parcels[r, c].population
        for r in max(1,center_r-5):min(grid.rows,center_r+5),
            c in max(1,center_c-5):min(grid.cols,center_c+5))
    outer_pop = sum(grid.parcels[r, c].population
        for r in 1:10, c in 1:10)  # corner region

    @test center_pop > outer_pop
end
```

### G7. Test capacity never exceeded

```julia
@testset "Settlement: Capacity Respected" begin
    cfg = SimConfig()
    cfg.transport_mode = :growth
    model = initialize_model(; seed=42, cfg=cfg)

    for _ in 1:20
        Agents.step!(model, 1)
    end

    grid = model.zone_grid
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        p.capacity > 0 || continue
        @test p.population <= p.capacity + 1  # +1 tolerance for race conditions
    end
end
```

### G8. Test transport mode gating

```julia
@testset "Settlement: Transport Mode Growth" begin
    cfg = SimConfig()
    cfg.transport_mode = :growth
    model = initialize_model(; seed=42, cfg=cfg)

    # Routes should exist from init bootstrap
    @test any(r -> r.active, model.transit.routes)

    # Run 5 steps — routes should NOT change (frozen)
    initial_routes = length(filter(r -> r.active, model.transit.routes))
    for _ in 1:5
        Agents.step!(model, 1)
    end
    @test length(filter(r -> r.active, model.transit.routes)) == initial_routes
end
```

### G9. Config defaults

```julia
@testset "Settlement: Config Defaults" begin
    cfg = SimConfig()
    @test cfg.area_per_person_m2 == 35.0
    @test cfg.default_capacity_center == 15
    @test cfg.default_capacity_middle == 8
    @test cfg.default_capacity_outer == 4
    @test cfg.settlement_beta == 2.0
    @test cfg.enforce_school_distance == true
    @test cfg.transport_mode == :full
    @test cfg.settle_w_crowd == 0.20
    @test cfg.green_crowd_relief == 0.3
end
```

---

## Phase 16H: Satisfaction & Export Updates

### H1. `src/simulation/collectors.jl` — track capacity metrics

```julia
push!(history[:capacity_utilization], _capacity_utilization(grid))
push!(history[:eligible_cells], Float64(length(model.settlement_eligible)))
```

Add `:capacity_utilization` and `:eligible_cells` to `metrics_history` init in `model_init.jl`.

### H2. `src/export/export_data.jl` — export new config fields

Add to the transport config section:

```julia
"transport_mode" => string(cfg.transport_mode),
"area_per_person_m2" => cfg.area_per_person_m2,
"settlement_beta" => cfg.settlement_beta,
"enforce_school_distance" => cfg.enforce_school_distance,
```

### H3. `src/UrbanGrowth.jl` — export new functions

```julia
export compute_cell_capacity, compute_settlement_weights, compute_eligible_cells
export initialize_capacities!, update_capacities!
```

---

## Phase 16I: README & Docs

Update `README.md`:
- Add `make growth` target documentation
- Document `TRANSPORT=none` option
- Update "What It Simulates" with settlement model description
- Update project structure with `settlement.jl`

---

## Helper Functions Needed

Small utility functions to add in `step_functions.jl` or `settlement.jl`:

```julia
function _median_land_value(grid::ZoneGrid, cells::Vector{Tuple{Int,Int}})
    values = [grid.parcels[r, c].land_value for (r, c) in cells]
    sort!(values)
    return values[length(values) ÷ 2 + 1]
end

function _max_stop_boardings(model)
    best = 0.0
    for route in model.transit.routes
        route.active || continue
        for stop in route.stops
            stop.daily_boardings > best && (best = stop.daily_boardings)
        end
    end
    return best
end

function _capacity_utilization(grid::ZoneGrid)
    total_pop = 0
    total_cap = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        p.capacity > 0 || continue
        total_pop += p.population
        total_cap += p.capacity
    end
    return total_cap > 0 ? total_pop / total_cap : 0.0
end
```

---

## Implementation Order

```
A1 (config fields)
  → A2 (capacity field on LandParcel)
    → B1 (settlement.jl — pure functions)
      → G1-G5 (unit tests — verify settlement logic in isolation)
        → D1 (capacity on land transitions)
          → E1-E4 (model init — capacities, caches, weighted placement)
            → C1-C4 (step functions — weighted growth, transport gating, cap growth)
              → C5-C6 (satisfaction + relocation improvements)
                → G6-G9 (integration tests)
                  → H1-H3 (metrics, export, module exports)
                    → F1-F3 (growth script, frame renderer, Makefile)
                      → 16I (README)
```

## Verification

1. `mise exec -- julia --project=. test/runtests.jl` — all tests pass (existing + new)
2. `make headless` — full simulation still works (transport_mode = :full)
3. `make growth` — growth-only simulation completes, shows weighted settlement in logs
4. `FRAMES=1 make growth` — renders growth animation frames
5. `TRANSPORT=none make growth` — pure car baseline, no transit
6. Compare: `make growth` vs `make headless` — growth mode should show denser corridors near initial routes
7. Verify: no cell exceeds capacity after 80 steps
8. Verify: center fills before fringe (sprawl index lower with weighted settlement)

---

## Phase 17: GPU Grid Expansion + CPU Threading for Graph Ops

**Goal**: Maximize compute throughput — expand Metal kernels for grid-parallel work, add multi-threaded graph ops where beneficial.

**Revised after code analysis (2026-03-14):**
- B1 (walking sheds): already threaded — verify `JULIA_NUM_THREADS` is set
- B2 (transit matrix): dropped — n=77 stops, <1ms total, threading overhead exceeds benefit
- A3 (congestion): dropped — ~1000 agents × 4 rings, ~20ms, not worth GPU complexity
- A2 (land transitions): moved from GPU → CPU threading — heavy branching kills GPU occupancy

### 17A: GPU Neighborhood Stats Kernel

**Current:** `update_neighborhood_stats!` in `neighborhood.jl:26-61` — single-threaded nested loop, 40k cells × 169 neighbors = 6.8M cell accesses. **50-100ms/step.**

**Approach:** Add a new KernelAbstractions stencil kernel to `gpu_grid.jl`, following the existing `_ka_pop_stencil!` pattern. The current stencil only computes population sum at radius-4. The new kernel computes 4 outputs in one pass:

```julia
@kernel function _ka_neighborhood_stencil!(
    out_pop4, out_green4, out_service4, out_pop6,
    @Const(population), @Const(land_frac),  # land_frac is (6, rows, cols)
    rows::Int32, cols::Int32)
    r, c = @index(Global, NTuple)
    pop4 = 0.0f0; pop6 = 0.0f0
    green = 0.0f0; service = 0.0f0; count4 = 0f0

    for dr in Int32(-6):Int32(6), dc in Int32(-6):Int32(6)
        nr, nc = r + dr, c + dc
        (1 <= nr <= rows && 1 <= nc <= cols) || continue
        p = population[nr, nc]
        pop6 += p
        if -4 <= dr <= 4 && -4 <= dc <= 4
            pop4 += p
            # PARK=5, FARMLAND=1 in LandUse enum → indices in land_frac
            green += land_frac[5, nr, nc] + land_frac[1, nr, nc]
            # SHOP=3
            service += land_frac[3, nr, nc]
            count4 += 1.0f0
        end
    end

    out_pop4[r, c] = pop4
    out_green4[r, c] = count4 > 0f0 ? green / count4 : 0.0f0
    out_service4[r, c] = count4 > 0f0 ? service / count4 : 0.0f0
    out_pop6[r, c] = pop6
end
```

**Implementation steps:**

- [ ] A1a: Add 4 output `MtlMatrix{Float32}` buffers to `GPUGridState`: `nb_pop4`, `nb_green4`, `nb_service4`, `nb_pop6`. **Expected: 50-100ms → 10-20ms (3-5×).**
- [ ] A1b: Write `_ka_neighborhood_stencil!` kernel (dual radius-4/6, 4 outputs)
- [ ] A1c: Write `gpu_update_neighborhood_stats!(gpu)` wrapper — launches kernel, syncs results back to `LandParcel` fields
- [ ] A1d: Batch with existing GPU pass — call neighborhood stencil in same upload/download cycle as land values. Saves ~5-10ms sync overhead by reusing already-uploaded `population` and `land_frac` arrays
- [ ] A1e: CPU fallback — existing `update_neighborhood_stats!` remains as fallback in the `catch` block
- [ ] A1f: Verify numerical equivalence (Float32 GPU vs Float64 CPU, tolerance <5% relative)

**Data flow:**
```
CPU parcels → sync_to_gpu! (population, land_frac already uploaded for land values)
  → _ka_neighborhood_stencil! (GPU, ~10-20ms)
  → sync results back → write to parcel.nearby_population, nearby_green_frac, etc.
```

### 17B: CPU-Threaded Land Transitions

**Current:** `apply_land_transitions!` in `land_dynamics.jl:102-175` — two-phase approach: (1) scan all cells for transition decisions → collect into Vector, (2) apply transitions sequentially. Phase 1 is embarrassingly parallel (read-only on parcel state). **50-100ms/step.**

**Why not GPU:** Decision phase has 4 conditional branches with early exits, neighborhood reads (radius-2 for shop adjacency check), and `rand()` calls. GPU warp divergence would kill performance. CPU threading is the right fit.

**Approach:** Thread the decision scan (phase 1), keep sequential apply (phase 2):

```julia
function apply_land_transitions!(grid::ZoneGrid, cfg::SimConfig)
    R, C = grid.rows, grid.cols
    # Phase 1: parallel scan — each thread collects local transitions
    chunks = Iterators.partition(1:R, max(1, R ÷ Threads.nthreads()))
    local_transitions = Vector{Vector{Tuple{Int,Int,LandUse}}}(undef, length(chunks))

    Threads.@threads for (idx, row_range) in collect(enumerate(chunks))
        local_t = Tuple{Int,Int,LandUse}[]
        for r in row_range, c in 1:C
            # ... existing decision logic (read-only on grid) ...
            # Use thread-local RNG: rand(Xoshiro(hash(r, c, step)))
        end
        local_transitions[idx] = local_t
    end

    transitions = reduce(vcat, local_transitions)

    # Phase 2: sequential apply (writes to grid, must be serial)
    for (r, c, new_use) in transitions
        # ... existing blend logic ...
    end
    return length(transitions)
end
```

**Implementation steps:**

- [ ] B1a: Partition grid rows into `nthreads()` chunks. **Expected: 50-100ms → 15-30ms (2-4× with 8 threads). Lower scaling due to rand() and neighborhood reads causing cache contention.**
- [ ] B1b: Each thread collects transitions into thread-local Vector (no locks needed)
- [ ] B1c: Thread-safe RNG — use seeded `Xoshiro` per-thread or `Random.TaskLocalRNG()` to avoid contention on global RNG. Critical: `rand() < 0.3` in shop adjacency check and `rand() < 0.6` in gentrification must be deterministic per cell for reproducibility
- [ ] B1d: Verify: transitions identical to sequential version (same seed → same results, modulo ordering — order doesn't matter since transitions are applied atomically after scan)

### 17C: Verify Walking Shed Threading

**Current:** `compute_all_walking_sheds!` in `walking_shed.jl:101` already uses `Threads.@threads`. Pre-allocated result vector, each thread writes to distinct index. **Correctly parallelized.**

**Issue:** Threading only works if Julia is started with `JULIA_NUM_THREADS > 1`. Need to verify this is configured.

- [ ] C1: Add `JULIA_NUM_THREADS=auto` to Makefile targets (or document in README). `auto` uses all available cores on M4 Pro (14 threads)
- [ ] C2: Add startup log: `@info "Julia threads" n=Threads.nthreads()` in `run_export.jl` / `run_growth.jl` to surface misconfiguration
- [ ] C3: Verify: compare walking shed wall time with 1 thread vs `auto` — **Expected: 1-2s → 150-300ms (5-8×)**

### 17D: Thread Route Candidate Generation

**Current:** `_bootstrap_routes!` in `bus_optimizer.jl:140-142` calls three independent generators sequentially:
```julia
loop_candidates = generate_candidate_routes(model)    # reads model (immutable)
feeder_candidates = generate_feeder_routes(model)     # reads model (immutable)
radial_candidates = generate_radial_routes(model)     # reads model (immutable)
```
**100-300ms every 2 steps.**

**Approach:** `@spawn` each generator, `fetch` results:

```julia
t_loop = Threads.@spawn generate_candidate_routes(model)
t_feeder = Threads.@spawn generate_feeder_routes(model)
t_radial = Threads.@spawn generate_radial_routes(model)
candidates = vcat(fetch(t_loop), fetch(t_feeder), fetch(t_radial))
```

**Implementation steps:**

- [ ] D1a: Replace sequential calls with `@spawn`/`fetch` in `_bootstrap_routes!`. **Expected: 100-300ms → 40-100ms (2-3×, limited by slowest generator).**
- [ ] D1b: Same pattern in `_try_add_new_route!` (bus_optimizer.jl:681-684) which also calls all three generators in Phase 2
- [ ] D1c: Verify thread safety: all three generators only read `model.zone_grid`, `model.osm_graph_drive`, `model.config`, `model.map_features`, `model.transit` — confirm no writes to shared state
- [ ] D1d: Thread-safe RNG in generators — each generator may use `rand()` for heuristic decisions. Use `Xoshiro` seeded from main RNG per spawn

### 17E: Cache Route Candidates (Phase 2)

**Current:** `_try_add_new_route!` (bus_optimizer.jl:681-684) regenerates all candidates from scratch every optimization cycle (every 2 steps). This is wasteful when the underlying grid hasn't changed much.

**Approach:** Cache candidates and invalidate when grid population changes significantly:

```julia
# New model property
:cached_route_candidates => BusRoute[]
:cached_candidates_pop_hash => UInt64(0)  # hash of population distribution

function _should_regenerate_candidates(model)
    current_hash = hash(sum(p.population for p in model.zone_grid.parcels))
    return current_hash != model.cached_candidates_pop_hash
end
```

**Implementation steps:**

- [ ] E1a: Add `:cached_route_candidates` and `:cached_candidates_pop_hash` to model properties in `model_init.jl`
- [ ] E1b: In `_bootstrap_routes!`: store generated candidates + population hash after Phase 1
- [ ] E1c: In `_try_add_new_route!`: check `_should_regenerate_candidates(model)` — if false, reuse cached candidates; if true, regenerate and update cache. **Expected: save ~100-200ms on non-first optimization cycles when population hasn't shifted significantly.**
- [ ] E1d: Invalidation: always regenerate after land transitions (transition count > 0), since land use changes affect candidate scoring

### 17F: Verification & Benchmarks

- [ ] F1: All existing tests pass (60,522+)
- [ ] F2: Numerical equivalence: GPU neighborhood stats vs CPU (Float32 tolerance <5%)
- [ ] F3: Deterministic transitions: threaded land transitions produce same result set as sequential (order-independent)
- [ ] F4: Benchmark report comparing per-operation timings before/after:

| Operation | Before | After | Method |
|-----------|--------|-------|--------|
| Neighborhood stats | 50-100ms | 10-20ms | GPU stencil (A1) |
| Land transitions | 50-100ms | 15-30ms | CPU threads (B1) |
| Walking sheds | 1-2s | 150-300ms | Already threaded, verify JULIA_NUM_THREADS (C) |
| Route candidates | 100-300ms | 40-100ms | @spawn 3-way (D) |
| Candidate regen (Phase 2) | 100-200ms | ~0ms (cached) | Cache + invalidation (E) |

- [ ] F5: Document `JULIA_NUM_THREADS=auto` in README and Makefile

### Implementation Order

```
C1-C3 (verify threading works — 10 min, biggest potential win)
  → A1a-A1f (GPU neighborhood stencil — reuses existing GPU infra)
    → B1a-B1d (threaded land transitions — straightforward)
      → D1a-D1d (threaded route candidates — simple @spawn)
        → E1a-E1d (candidate caching — low effort)
          → F1-F5 (verification + benchmarks)
```

---

## Dropped Items (after code analysis)

- ~~B2: Thread transit time matrix~~ — n=77 stops, <1ms total. Threading overhead exceeds benefit.
- ~~A3: GPU congestion counting~~ — ~1000 agents × 4 rings, ~20ms. Not worth GPU kernel complexity.
- ~~GPU population coverage map~~ — moderate effort for ~50ms gain. Deferred.

---

## Future — Agent Demographics + Dynamic Work Assignment

Significant model extensions deferred until core dynamics are validated:
- **F1: Household Types** — :single, :couple, :family, :elderly with differentiated behavior
- **F2: Dynamic Work Assignment** — annual job-change probability (~5%), gravity model re-assignment
