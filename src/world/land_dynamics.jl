"""
Land use transitions driven by development pressure.
Each step, parcels with high pressure may transition:
  FARMLAND → RESIDENTIAL or SHOP
  VACANT → SHOP (if near existing shops) or RESIDENTIAL
"""

"""
    update_development_pressure!(grid::ZoneGrid, cfg::SimConfig)

Compute development pressure for each parcel based on:
  P = clamp(w_pop * nearby_pop + w_road * road_access + w_value * (V/build_cost) - w_zone * zone_penalty, 0, 1)

- nearby_pop: normalized population in adjacent cells (radius-4 neighborhood at 50m)
- road_access: 1.0 if nearest_node exists, 0.5 otherwise (proxy for road proximity)
- V/build_cost: profitability ratio
- zone_penalty: 0 for FARMLAND/VACANT (easy to develop), higher for PARK/WORK
"""
function update_development_pressure!(grid::ZoneGrid, cfg::SimConfig)
    max_local_pop = max(1, maximum(p.population for p in grid.parcels))
    radius = 4  # 4 cells × 50m = 200m

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        dom = dominant_use(parcel)

        # Already developed land doesn't need pressure calculation
        if dom in (RESIDENTIAL, SHOP, WORK)
            parcel.development_pressure = 0.0
            continue
        end

        # Nearby population (radius neighborhood, normalized)
        nearby_pop = 0
        for dr in -radius:radius, dc in -radius:radius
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

        # Zone penalty based on dominant use: how hard is it to convert?
        zone_penalty = if dom == PARK
            0.8  # parks are protected
        elseif dom == FARMLAND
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
Updates the LandMix to shift toward the new dominant use while preserving
some fraction of the original character (mixed-use transitions).

FARMLAND → mostly RESIDENTIAL (default) or SHOP (if adjacent to shops)
VACANT → SHOP (if adjacent to shops) or RESIDENTIAL
"""
function apply_land_transitions!(grid::ZoneGrid, cfg::SimConfig)
    transitions = Tuple{Int,Int,LandUse}[]

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        parcel.development_pressure < cfg.dev_threshold && continue
        dom = dominant_use(parcel)
        dom in (RESIDENTIAL, SHOP, WORK) && continue

        # Check if adjacent to shops (within radius 2 for 50m cells ≈ 100m)
        near_shop = false
        for dr in -2:2, dc in -2:2
            (dr == 0 && dc == 0) && continue
            nr, nc = r + dr, c + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                if has_use(grid.parcels[nr, nc].land_mix, SHOP; threshold=0.2)
                    near_shop = true
                    break
                end
            end
        end

        new_use = if near_shop && rand() < 0.3
            SHOP
        else
            RESIDENTIAL
        end

        push!(transitions, (r, c, new_use))
    end

    # Apply transitions: shift LandMix toward new use (80% new, 20% existing)
    for (r, c, new_use) in transitions
        parcel = grid.parcels[r, c]
        old_mix = parcel.land_mix
        new_pure = pure_mix(new_use)
        # Blend: 80% new dominant + 20% of old character
        blended = ntuple(i -> 0.8 * new_pure[i] + 0.2 * old_mix[i], 6)
        parcel.land_mix = blended
    end

    length(transitions) > 0 && @info "Land transitions" count=length(transitions)
end
