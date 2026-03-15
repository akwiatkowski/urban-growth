"""
Settlement model: cell capacity, eligibility, and attractiveness weights.

Pure functions of grid state — no model dependency. All settlement decisions
are based on parcel properties, config parameters, and pre-computed neighborhood
statistics. This makes the module fully testable with synthetic grids.

Research basis:
- Capacity: GUS 2021 avg dwelling space 29 m²/person, ~35 m² gross
- Park-density trade-off: McCord et al. (2014) — apartments near parks +42-49% premium
- School distance: 2023 Polish spatial planning reform — 1500m (cities >100k) / 3000m (others)
"""

"""
    compute_cell_capacity(parcel::LandParcel, cfg::SimConfig) -> Int

Compute maximum population capacity for a cell based on building stock.

If the cell has building data (building_area_m2 > 0), capacity is derived from
gross floor area divided by area_per_person_m2 (default 35 m²/person, GUS 2021).

Otherwise, uses distance-based fallback:
  - center (<1km): default_capacity_center (40, ~4-story building)
  - middle (1-3km): default_capacity_middle (12, terraced house)
  - outer (>3km): default_capacity_outer (4, single-family)

Non-residential cells (dominant use = PARK, WORK, FARMLAND) get min_capacity.
"""
function compute_cell_capacity(parcel::LandParcel, cfg::SimConfig)::Int
    dom = dominant_use(parcel)

    # Non-residential cells: minimal capacity (e.g. caretaker dwelling)
    if dom in (PARK, WORK, FARMLAND, VACANT)
        return cfg.min_capacity
    end

    # Building stock available: derive from area
    if parcel.building_area_m2 > 0.0
        # Assume average 2 stories for residential buildings in Polish small towns
        gross_area = parcel.building_area_m2 * 2.0
        cap = round(Int, gross_area / cfg.area_per_person_m2)
        return max(cap, cfg.min_capacity)
    end

    # Distance-based fallback
    d = parcel.distance_to_center_km
    if d < 1.0
        return cfg.default_capacity_center
    elseif d < 3.0
        return cfg.default_capacity_middle
    else
        return cfg.default_capacity_outer
    end
end

"""
    initialize_capacities!(grid::ZoneGrid, cfg::SimConfig)

Set capacity for all cells at model init. Called once after precompute_static_fields!
so that distance_to_center_km and building_area_m2 are available.
"""
function initialize_capacities!(grid::ZoneGrid, cfg::SimConfig)
    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].capacity = compute_cell_capacity(grid.parcels[r, c], cfg)
    end
end

"""
    update_capacities!(grid::ZoneGrid, cfg::SimConfig)

Grow capacity on near-full cells with high development pressure.
Called each model step. A cell's capacity increases when:
  1. Occupancy (population / capacity) >= capacity_growth_occupancy (default 0.8)
  2. Development pressure >= dev_threshold (reusing existing threshold)

This models densification — when demand is high in an attractive area,
the building stock expands (new floors, infill, subdivision).
"""
function update_capacities!(grid::ZoneGrid, cfg::SimConfig)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        parcel.capacity <= 0 && continue

        occupancy = parcel.population / parcel.capacity
        if occupancy >= cfg.capacity_growth_occupancy &&
                parcel.development_pressure >= cfg.dev_threshold
            growth = max(1, round(Int, parcel.capacity * cfg.capacity_growth_rate))
            parcel.capacity += growth
        end
    end
end

"""
    compute_eligible_cells(grid::ZoneGrid, cfg::SimConfig) -> Vector{Tuple{Int,Int}}

Find cells eligible for new settlement. A cell is eligible when:
  1. Has residential or shop use (can house people)
  2. Has remaining capacity (population < capacity)
  3. Has road access (nearest_node > 0)
  4. Optionally: within school distance if enforce_school_distance is true
"""
function compute_eligible_cells(grid::ZoneGrid, cfg::SimConfig)::Vector{Tuple{Int,Int}}
    eligible = Tuple{Int,Int}[]

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]

        # Must be residential/shop
        (has_use(parcel.land_mix, RESIDENTIAL) || has_use(parcel.land_mix, SHOP)) || continue

        # Must have remaining capacity
        parcel.population < parcel.capacity || continue

        # Must have road access
        parcel.nearest_node > 0 || continue

        # School distance constraint (opt-in)
        if cfg.enforce_school_distance && cfg.w_school > 0.0
            parcel.school_proximity > 0.0 || continue
        end

        push!(eligible, (r, c))
    end

    return eligible
end

"""
    _transit_quality(parcel::LandParcel, max_boardings::Float64, cfg::SimConfig) -> Float64

Transit quality score for a cell, combining transit_score (proximity to stops
weighted by frequency) with stop ridership data when available.

Returns 0.0-1.0: higher = better transit access.
"""
function _transit_quality(parcel::LandParcel, max_boardings::Float64,
                          cfg::SimConfig)::Float64
    # transit_score is already 0-1 from walking shed computation
    # Weight it toward actual usage when ridership data exists
    base = parcel.transit_score
    if max_boardings > 0.0
        # Blend with ridership-normalized score
        ridership_norm = min(1.0, base * max_boardings / cfg.transit_ridership_reference)
        return 0.7 * base + 0.3 * ridership_norm
    end
    return base
end

"""
    _median_land_value(grid::ZoneGrid, cells::Vector{Tuple{Int,Int}}) -> Float64

Compute median land value across a set of cells. Used for normalization
in settlement weight computation.
"""
function _median_land_value(grid::ZoneGrid, cells::Vector{Tuple{Int,Int}})::Float64
    isempty(cells) && return 1.0
    values = Float64[grid.parcels[r, c].land_value for (r, c) in cells]
    sort!(values)
    n = length(values)
    return n % 2 == 0 ? (values[n÷2] + values[n÷2+1]) / 2.0 : values[(n+1)÷2]
end

"""
    compute_settlement_weights(grid, cfg, eligible, median_price, max_boardings) -> Vector{Float64}

Compute attractiveness weights for eligible cells. Higher weight = more attractive
for new residents. Weights are used for weighted sampling in growth and relocation.

Components (all 0-1, weighted by settle_w_* config):
  - service: nearby SHOP fraction (neighborhood stats)
  - transit: transit quality (stop proximity × frequency)
  - green: nearby green fraction (PARK + FARMLAND)
  - center: centrality (1 / (1 + d_center))
  - road: road access (1.0 if nearest_node > 0, 0.5 otherwise)
  - crowd: crowding penalty (1 - occupancy), softened by parks
  - price: affordability (median_value / (value + 1))

The final weight uses softmax with settlement_beta temperature:
  w_i = exp(β × score_i)
"""
function compute_settlement_weights(grid::ZoneGrid, cfg::SimConfig,
                                     eligible::Vector{Tuple{Int,Int}},
                                     median_price::Float64,
                                     max_boardings::Float64)::Vector{Float64}
    n = length(eligible)
    n == 0 && return Float64[]

    scores = Vector{Float64}(undef, n)

    for (idx, (r, c)) in enumerate(eligible)
        parcel = grid.parcels[r, c]

        # Service access: SHOP fraction in neighborhood
        service = parcel.nearby_service_frac

        # Transit quality
        transit = _transit_quality(parcel, max_boardings, cfg)

        # Green space
        green = parcel.nearby_green_frac

        # Centrality
        center = 1.0 / (1.0 + parcel.distance_to_center_km)

        # Road access
        road = parcel.nearest_node > 0 ? 1.0 : 0.5

        # Crowding: lower occupancy = more attractive
        occupancy = parcel.capacity > 0 ? parcel.population / parcel.capacity : 1.0
        crowd = 1.0 - clamp(occupancy, 0.0, 1.0)

        # Park-density interaction: parks soften crowding penalty
        if green > cfg.green_crowd_threshold
            # Relief: reduce occupancy discomfort near green space
            crowd = crowd + (1.0 - crowd) * cfg.green_crowd_relief
        end

        # Affordability: cheaper relative to median = more attractive
        price = median_price / (parcel.land_value + 1.0)
        price = clamp(price, 0.0, 2.0) / 2.0  # normalize to 0-1

        # Weighted sum
        score = cfg.settle_w_service * service +
                cfg.settle_w_transit * transit +
                cfg.settle_w_green * green +
                cfg.settle_w_center * center +
                cfg.settle_w_road * road +
                cfg.settle_w_crowd * crowd +
                cfg.settle_w_price * price

        scores[idx] = score
    end

    # Softmax with temperature β: w_i = exp(β × score_i)
    # Subtract max for numerical stability
    max_score = maximum(scores)
    weights = exp.(cfg.settlement_beta .* (scores .- max_score))

    # Normalize to probability distribution
    total = sum(weights)
    if total > 0.0
        weights ./= total
    else
        fill!(weights, 1.0 / n)
    end

    return weights
end

"""
    adjust_weights_for_preference!(weights, eligible, grid, preference::Symbol)

Adjust settlement weights based on an agent's location preference.

Multiplies base weights by preference-specific bonuses:
  - :urban  → +20% centrality, +10% service access
  - :village → +20% green space, +10% low occupancy
  - :suburban → no adjustment (neutral baseline)

Weights are renormalized to sum to 1.0 after adjustment.
"""
function adjust_weights_for_preference!(weights::Vector{Float64},
                                         eligible::Vector{Tuple{Int,Int}},
                                         grid::ZoneGrid,
                                         preference::Symbol)
    preference == :suburban && return  # no adjustment for baseline
    length(weights) == length(eligible) || return

    for (idx, (r, c)) in enumerate(eligible)
        parcel = grid.parcels[r, c]
        mult = 1.0

        if preference == :urban
            # Bonus for centrality and services
            centrality = 1.0 / (1.0 + parcel.distance_to_center_km)
            mult += 0.20 * centrality + 0.10 * parcel.nearby_service_frac
        elseif preference == :village
            # Bonus for green space and low density
            green = parcel.nearby_green_frac
            occupancy = parcel.capacity > 0 ? parcel.population / parcel.capacity : 1.0
            low_density = max(0.0, 1.0 - occupancy)
            mult += 0.20 * green + 0.10 * low_density
        end

        weights[idx] *= mult
    end

    # Renormalize
    total = sum(weights)
    if total > 0.0
        weights ./= total
    end
end

"""
    _capacity_utilization(grid::ZoneGrid) -> Float64

Average capacity utilization across all residential cells.
Used as a summary metric (0.0 = empty, 1.0 = full).
"""
function _capacity_utilization(grid::ZoneGrid)::Float64
    total_pop = 0
    total_cap = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        (has_use(p.land_mix, RESIDENTIAL) || has_use(p.land_mix, SHOP)) || continue
        p.capacity > 0 || continue
        total_pop += p.population
        total_cap += p.capacity
    end
    return total_cap > 0 ? total_pop / total_cap : 0.0
end
