"""
Land use transitions driven by development pressure and vacancy/decline.

Growth transitions (original):
  FARMLAND → RESIDENTIAL or SHOP
  VACANT → SHOP (if near existing shops) or RESIDENTIAL

Decline transitions (Phase 12F — bidirectional):
  SHOP → VACANT (vacancy_quarters ≥ 8, no business + low nearby population)
  RESIDENTIAL → VACANT (vacancy_quarters ≥ 12, pop=0 + last satisfaction < 0.2)
  WORK → SHOP or RESIDENTIAL (gentrification: inner ring, land value > 2× build cost)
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
    max_local_pop = max(1, maximum(p.nearby_population for p in grid.parcels))

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        dom = dominant_use(parcel)

        # Already developed land doesn't need pressure calculation
        if dom in (RESIDENTIAL, SHOP, WORK)
            parcel.development_pressure = 0.0
            continue
        end

        # Use pre-computed neighborhood population (Phase 12D)
        pop_score = parcel.nearby_population / max_local_pop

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
    update_vacancy_tracking!(grid::ZoneGrid)

Update vacancy_quarters counters on each parcel. Called once per step.
  - SHOP/WORK with 0 jobs and low nearby pop: increment vacancy counter
  - RESIDENTIAL with 0 population: increment vacancy counter
  - All others: reset to 0
"""
function update_vacancy_tracking!(grid::ZoneGrid)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        dom = dominant_use(parcel)

        if dom == SHOP || dom == WORK
            if parcel.jobs == 0 && parcel.nearby_population < 10
                parcel.vacancy_quarters += 1
            else
                parcel.vacancy_quarters = 0
            end
        elseif dom == RESIDENTIAL
            if parcel.population == 0
                parcel.vacancy_quarters += 1
            else
                parcel.vacancy_quarters = 0
            end
        else
            parcel.vacancy_quarters = 0
        end
    end
end

"""
    apply_land_transitions!(grid, cfg) -> Int

Apply both growth and decline transitions. Returns total count.

Growth: parcels with high development pressure transition to RESIDENTIAL/SHOP.
Decline: parcels with prolonged vacancy revert to VACANT; inner-ring WORK
  with high land value converts to SHOP/RESIDENTIAL (gentrification).
"""
function apply_land_transitions!(grid::ZoneGrid, cfg::SimConfig)
    transitions = Tuple{Int,Int,LandUse}[]

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        dom = dominant_use(parcel)

        # ── Growth transitions ────────────────────────────────────────────
        if parcel.development_pressure >= cfg.dev_threshold && dom ∉ (RESIDENTIAL, SHOP, WORK)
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
            continue  # don't also check decline on the same cell
        end

        # ── Decline transitions (Phase 12F) ───────────────────────────────

        # SHOP → VACANT: prolonged vacancy, no business activity, low population
        if dom == SHOP && parcel.vacancy_quarters >= 8
            push!(transitions, (r, c, VACANT))
            continue
        end

        # RESIDENTIAL → VACANT: prolonged emptiness with low historical satisfaction
        if dom == RESIDENTIAL && parcel.vacancy_quarters >= 12 &&
                parcel.last_satisfaction < 0.2
            push!(transitions, (r, c, VACANT))
            continue
        end

        # WORK → SHOP/RESIDENTIAL: gentrification in inner ring
        # When land value > 2× build cost, industrial land gets redeveloped
        if dom == WORK && parcel.distance_to_center_km < 2.0 &&
                parcel.land_value > 2.0 * cfg.build_cost
            # Inner ring: more likely commercial; outer would be residential
            new_use = rand() < 0.6 ? SHOP : RESIDENTIAL
            push!(transitions, (r, c, new_use))
            continue
        end
    end

    # Apply transitions: shift LandMix toward new use (80% new, 20% existing)
    for (r, c, new_use) in transitions
        parcel = grid.parcels[r, c]
        old_mix = parcel.land_mix
        new_pure = pure_mix(new_use)
        # Blend: 80% new dominant + 20% of old character
        blended = ntuple(i -> 0.8 * new_pure[i] + 0.2 * old_mix[i], 6)
        parcel.land_mix = blended
        # Reset vacancy counter after transition
        parcel.vacancy_quarters = 0

        # Set capacity on newly developed cells (Phase 16)
        if new_use == RESIDENTIAL || new_use == SHOP
            parcel.capacity = max(cfg.min_capacity, compute_cell_capacity(parcel, cfg))
        end
    end

    n = length(transitions)
    n > 0 && @info "Land transitions" count=n
    return n
end
