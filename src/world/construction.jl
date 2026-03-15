"""
Construction system for organic urban growth (Phase 18B).

When young agents need to settle but eligible cells are at capacity,
new buildings can be constructed on FARMLAND/VACANT cells near existing
development and roads. This makes the city visibly expand on the density map.

Construction follows the edge-growth pattern typical of Polish peri-urban areas:
new buildings appear along roads adjacent to existing settlements, not in
isolated greenfield locations.
"""

"""
    ConstructionEvent

Record of a single construction action. Logged for JSON export and analysis.
"""
struct ConstructionEvent
    step::Int                     # simulation step when built
    cell::Tuple{Int,Int}          # (row, col) in grid
    capacity_before::Int          # cell capacity before construction
    capacity_after::Int           # cell capacity after construction
    usage::Symbol                 # :residential or :shop
    attractiveness::Float64       # settlement weight score of the site
    lat::Float64                  # geographic coordinates
    lon::Float64
end

"""
    find_construction_sites(grid, cfg) -> Vector{Tuple{Tuple{Int,Int}, Float64}}

Find cells eligible for new construction, scored by attractiveness.

A cell qualifies when:
1. Dominant use is FARMLAND or VACANT (undeveloped land)
2. Has at least one neighbor (within `construction_radius_cells` ≈ 100m)
   with existing buildings (`building_count > 0`)
3. Has road access (`nearest_node > 0`)

Returns vector of (cell, score) pairs sorted by score descending.
"""
function find_construction_sites(grid::ZoneGrid, cfg::SimConfig)::Vector{Tuple{Tuple{Int,Int}, Float64}}
    radius = cfg.construction_radius_cells
    sites = Tuple{Tuple{Int,Int}, Float64}[]

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        dom = dominant_use(parcel)

        # Must be undeveloped land
        (dom == FARMLAND || dom == VACANT) || continue

        # Must have road access
        parcel.nearest_node > 0 || continue

        # Must have a built neighbor within radius
        has_built_neighbor = false
        for dr in -radius:radius, dc in -radius:radius
            (dr == 0 && dc == 0) && continue
            nr, nc = r + dr, c + dc
            (1 <= nr <= grid.rows && 1 <= nc <= grid.cols) || continue
            if grid.parcels[nr, nc].building_count > 0
                has_built_neighbor = true
                break
            end
        end
        has_built_neighbor || continue

        # Score using settlement weight components (simplified — no transit data)
        # Reuses the same attractiveness factors as settlement model.
        service = parcel.nearby_service_frac
        green = parcel.nearby_green_frac
        center = 1.0 / (1.0 + parcel.distance_to_center_km)
        road = 1.0  # guaranteed by filter above

        score = cfg.settle_w_service * service +
                cfg.settle_w_green * green +
                cfg.settle_w_center * center +
                cfg.settle_w_road * road

        push!(sites, ((r, c), score))
    end

    # Sort by score descending (best sites first)
    sort!(sites, by=x -> -x[2])
    return sites
end

"""
    execute_construction!(grid, cfg, cell, step) -> ConstructionEvent

Build on an undeveloped cell:
1. Compute reference capacity from neighboring cells with buildings
2. Derive new building area (reference capacity × area_per_person / 2 stories)
3. Transition land_mix to 80% RESIDENTIAL + 20% existing
4. Update building_count, building_area_m2, capacity
5. Return a ConstructionEvent for logging

The reference capacity approach means new buildings match the character of
their neighborhood — dense near town center, sparse in villages.
"""
function execute_construction!(grid::ZoneGrid, cfg::SimConfig,
                                cell::Tuple{Int,Int}, step::Int)::ConstructionEvent
    r, c = cell
    parcel = grid.parcels[r, c]
    capacity_before = parcel.capacity

    # Reference capacity: mean capacity of neighboring cells with buildings
    radius = cfg.construction_radius_cells
    neighbor_caps = Int[]
    for dr in -radius:radius, dc in -radius:radius
        (dr == 0 && dc == 0) && continue
        nr, nc = r + dr, c + dc
        (1 <= nr <= grid.rows && 1 <= nc <= grid.cols) || continue
        np = grid.parcels[nr, nc]
        np.building_count > 0 && push!(neighbor_caps, np.capacity)
    end

    ref_capacity = if isempty(neighbor_caps)
        # Fallback: distance-based
        parcel.distance_to_center_km < 1.0 ? cfg.default_capacity_center :
        parcel.distance_to_center_km < 3.0 ? cfg.default_capacity_middle :
        cfg.default_capacity_outer
    else
        clamp(round(Int, sum(neighbor_caps) / length(neighbor_caps)),
              cfg.min_capacity, cfg.default_capacity_center)
    end

    # Derive building area: capacity × area_per_person / 2 (2-story assumption)
    # This is the footprint area — compute_cell_capacity will multiply by 2 stories
    new_area = ref_capacity * cfg.area_per_person_m2 / 2.0

    # Update parcel building stock
    parcel.building_count += 1
    parcel.building_area_m2 += new_area

    # Transition land_mix: 80% RESIDENTIAL + 20% existing character
    old_mix = parcel.land_mix
    new_pure = pure_mix(RESIDENTIAL)
    blended = ntuple(i -> 0.8 * new_pure[i] + 0.2 * old_mix[i], 6)
    parcel.land_mix = blended

    # Recompute capacity from new building stock
    parcel.capacity = compute_cell_capacity(parcel, cfg)

    # Reset vacancy counter (newly developed)
    parcel.vacancy_quarters = 0

    # Attractiveness score (for export)
    attract = 1.0 / (1.0 + parcel.distance_to_center_km) + parcel.nearby_service_frac

    return ConstructionEvent(
        step, cell,
        capacity_before, parcel.capacity,
        :residential, attract,
        parcel.center_lat, parcel.center_lon
    )
end
