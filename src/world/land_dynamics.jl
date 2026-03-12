"""
Land use transitions driven by development pressure.
Each step, parcels with high pressure may transition:
  FARMLAND → RESIDENTIAL or COMMERCIAL
  VACANT → COMMERCIAL (if near existing commercial)
"""

"""
    update_development_pressure!(grid::ZoneGrid, cfg::SimConfig)

Compute development pressure for each parcel based on:
  P = clamp(w_pop * nearby_pop + w_road * road_access + w_value * (V/build_cost) - w_zone * zone_penalty, 0, 1)

- nearby_pop: normalized population in adjacent cells (8-neighborhood)
- road_access: 1.0 if nearest_node exists, 0.5 otherwise (proxy for road proximity)
- V/build_cost: profitability ratio
- zone_penalty: 0 for FARMLAND/VACANT (easy to develop), higher for PARK/INDUSTRIAL
"""
function update_development_pressure!(grid::ZoneGrid, cfg::SimConfig)
    max_local_pop = max(1, maximum(p.population for p in grid.parcels))

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]

        # Already developed land doesn't need pressure calculation
        if parcel.land_use in (RESIDENTIAL, COMMERCIAL, INDUSTRIAL)
            parcel.development_pressure = 0.0
            continue
        end

        # Nearby population (8-neighborhood, normalized)
        nearby_pop = 0
        for dr in -1:1, dc in -1:1
            (dr == 0 && dc == 0) && continue
            nr, nc = r + dr, c + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                nearby_pop += grid.parcels[nr, nc].population
            end
        end
        pop_score = nearby_pop / max_local_pop

        # Road access: binary proxy (parcel has a nearby road node)
        road_score = parcel.nearest_node > 0 ? 1.0 : 0.5

        # Profitability: land value relative to build cost
        value_score = clamp(parcel.land_value / cfg.build_cost, 0.0, 1.0)

        # Zone penalty: how hard is it to convert this land use?
        zone_penalty = if parcel.land_use == PARK
            0.8  # parks are protected
        elseif parcel.land_use == FARMLAND
            0.1  # farmland converts easily
        else
            0.0  # vacant converts trivially
        end

        P = cfg.w_pop * pop_score + cfg.w_road * road_score +
            cfg.w_value * value_score - cfg.w_zone * zone_penalty
        parcel.development_pressure = clamp(P, 0.0, 1.0)
    end
end

"""
    apply_land_transitions!(grid::ZoneGrid, cfg::SimConfig)

Transition parcels whose development_pressure exceeds the threshold.
FARMLAND → RESIDENTIAL (default) or COMMERCIAL (if adjacent to existing commercial)
VACANT → COMMERCIAL (if adjacent) or RESIDENTIAL
"""
function apply_land_transitions!(grid::ZoneGrid, cfg::SimConfig)
    transitions = Tuple{Int,Int,LandUse}[]

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        parcel.development_pressure < cfg.dev_threshold && continue
        parcel.land_use in (RESIDENTIAL, COMMERCIAL, INDUSTRIAL) && continue

        # Check if adjacent to commercial
        near_commercial = false
        for dr in -1:1, dc in -1:1
            (dr == 0 && dc == 0) && continue
            nr, nc = r + dr, c + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                if grid.parcels[nr, nc].land_use == COMMERCIAL
                    near_commercial = true
                    break
                end
            end
        end

        new_use = if near_commercial && rand() < 0.3
            COMMERCIAL
        else
            RESIDENTIAL
        end

        push!(transitions, (r, c, new_use))
    end

    for (r, c, new_use) in transitions
        grid.parcels[r, c].land_use = new_use
    end

    length(transitions) > 0 && @info "Land transitions" count=length(transitions)
end
