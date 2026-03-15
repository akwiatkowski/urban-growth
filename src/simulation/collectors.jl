"""
Data collection: population, ridership, land use mix, sprawl index, energy.
Updates metrics_history in the model properties each step.
"""

"""
    collect_metrics!(model)

Compute and store current KPIs.
Uses fractional LandMix data for land use counts — a cell contributes
its RESIDENTIAL/SHOP fraction rather than a binary 1/0.

Energy tracking: computes per-mode transport energy consumption using
scientific constants from SimConfig (kWh per passenger-km).
Round-trip commute (×2) for each agent.
"""
function collect_metrics!(model)
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history
    cfg = model.config

    # Population, mode split, and energy: single pass over all residents.
    # All counters use agent.weight for correct aggregate totals when agent cap is active.
    pop = 0.0
    total_commute = 0.0
    total_sat = 0.0
    mode_car = 0.0
    mode_bus = 0.0
    mode_walk = 0.0
    mode_cycle = 0.0
    mode_train = 0.0

    # Energy accumulators (kWh per step)
    energy_walk = 0.0
    energy_cycle = 0.0
    energy_car = 0.0
    energy_bus = 0.0
    energy_train = 0.0

    for a in allagents(model)
        a isa Resident || continue
        w = a.weight
        pop += w
        total_commute += a.commute_time * w
        total_sat += a.satisfaction * w

        # Round-trip commute distance (local, from graph shortest path)
        d_round = a.cached_commute_km * 2.0

        if a.commute_mode == :car
            mode_car += w
            energy_car += d_round * cfg.energy_car * w
        elseif a.commute_mode == :bus
            mode_bus += w
            energy_bus += d_round * cfg.energy_bus * w
        elseif a.commute_mode == :cycle
            mode_cycle += w
            energy_cycle += d_round * cfg.energy_cycle * w
        elseif a.commute_mode == :train
            mode_train += w
            # Train distance: use shortest external city car_time_min × 40 km/h
            # (cached_commute_km is local grid distance, not the actual train trip)
            train_km = 20.0  # default fallback
            for city in cfg.external_cities
                city.train_time_min === nothing && continue
                train_km = min(train_km, city.car_time_min * 40.0 / 60.0)
            end
            energy_train += (train_km * 2.0) * cfg.energy_train * w
        else  # :walk
            mode_walk += w
            energy_walk += d_round * cfg.energy_walk * w
        end
    end

    push!(history[:population], Float64(pop))
    avg_commute = pop > 0 ? total_commute / pop : 0.0
    push!(history[:avg_commute], avg_commute)

    # Transit ridership
    push!(history[:transit_ridership], transit.total_ridership)

    # Average satisfaction
    avg_sat = pop > 0 ? total_sat / pop : 0.0
    push!(history[:avg_satisfaction], avg_sat)

    # Mode split counts
    push!(history[:mode_car], Float64(mode_car))
    push!(history[:mode_bus], Float64(mode_bus))
    push!(history[:mode_walk], Float64(mode_walk))
    push!(history[:mode_cycle], Float64(mode_cycle))
    push!(history[:mode_train], Float64(mode_train))

    # Energy metrics (kWh per step)
    energy_total = energy_walk + energy_cycle + energy_car + energy_bus + energy_train
    energy_per_capita = pop > 0 ? energy_total / pop : 0.0
    push!(history[:energy_total], energy_total)
    push!(history[:energy_per_capita], energy_per_capita)
    push!(history[:energy_car], energy_car)
    push!(history[:energy_bus], energy_bus)
    push!(history[:energy_train], energy_train)
    # Transit = bus + train
    push!(history[:energy_transit], energy_bus + energy_train)
    push!(history[:energy_walk], energy_walk)
    push!(history[:energy_cycle], energy_cycle)
    # Active = walk + cycle (human-powered or e-assist)
    push!(history[:energy_active], energy_walk + energy_cycle)

    # Sprawl index: fraction of developed land in outer ring (>3km from center)
    # Uses fractional LandMix: a cell is "developed" proportional to its
    # RESIDENTIAL + SHOP + WORK fractions
    outer_developed = 0.0
    outer_total = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if p.distance_to_center_km > 3.0
            outer_total += 1
            mix = p.land_mix
            outer_developed += fraction(mix, RESIDENTIAL) + fraction(mix, SHOP) + fraction(mix, WORK)
        end
    end
    sprawl = outer_total > 0 ? outer_developed / outer_total : 0.0
    push!(history[:sprawl_index], sprawl)

    # Land use: sum of fractions across all cells (fractional cell counts)
    res_frac = sum(fraction(grid.parcels[r, c].land_mix, RESIDENTIAL)
                   for r in 1:grid.rows, c in 1:grid.cols)
    shop_frac = sum(fraction(grid.parcels[r, c].land_mix, SHOP)
                    for r in 1:grid.rows, c in 1:grid.cols)
    push!(history[:residential_zones], res_frac)
    push!(history[:commercial_zones], shop_frac)

    # Active bus routes
    push!(history[:bus_routes_active], Float64(count(r -> r.active, transit.routes)))

    # Congestion V/C ratios (Phase 12A)
    cong = model.congestion
    if cong !== nothing && cong.n_rings >= 1
        vc_inner = cong.ring_volume[1] / cong.ring_capacity[1]
        vc_outer = cong.ring_volume[end] / cong.ring_capacity[end]
        push!(history[:congestion_inner], vc_inner)
        push!(history[:congestion_outer], vc_outer)
    else
        push!(history[:congestion_inner], 0.0)
        push!(history[:congestion_outer], 0.0)
    end

    # Mode stability + effective budget tracking
    push!(history[:mode_stability], model.mode_stability)
    push!(history[:bus_budget_effective], cfg.bus_budget)

    # Settlement model metrics (Phase 16)
    push!(history[:capacity_utilization], UrbanGrowth._capacity_utilization(grid))
    push!(history[:eligible_cells], Float64(length(model.settlement_eligible)))

    # Organic growth lifecycle metrics (Phase 18) + demographics (Phase 20C)
    n_young = 0
    n_mature_count = 0
    n_yp = 0.0; n_fam = 0.0; n_cpl = 0.0; n_ret = 0.0
    for a in allagents(model)
        a isa Resident || continue
        w = a.weight
        if a.maturity == :young
            n_young += 1
        else
            n_mature_count += 1
        end
        # Household type demographics (weighted)
        ht = a.household_type
        if ht == :young_professional
            n_yp += w
        elseif ht == :family
            n_fam += w
        elseif ht == :couple
            n_cpl += w
        elseif ht == :retiree
            n_ret += w
        end
    end
    push!(history[:young_agents], Float64(n_young))
    push!(history[:mature_agents], Float64(n_mature_count))

    # Demographic counts (Phase 20C)
    push!(history[:demo_young_professional], n_yp)
    push!(history[:demo_family], n_fam)
    push!(history[:demo_couple], n_cpl)
    push!(history[:demo_retiree], n_ret)
    push!(history[:constructions], Float64(model.constructions_this_step))
    push!(history[:merges], Float64(model.merges_this_step))

    # Commercial construction count (Phase 20A)
    push!(history[:commercial_constructions], Float64(model.commercial_constructions_this_step))

    # Municipal budget metrics (Phase 20B)
    push!(history[:municipal_revenue], Float64(model.municipal_revenue))
    push!(history[:municipal_property_tax], Float64(model.municipal_property_tax))
    push!(history[:municipal_income_tax], Float64(model.municipal_income_tax))
    push!(history[:transit_budget_computed], Float64(cfg.bus_budget))

    # ── Per-cell population snapshot for growth corridor detection ────────
    # Records population every `bus_reoptimize_interval` steps to detect
    # village growth trends without excessive memory use.
    pop_hist = model.population_history
    if model.step_count % cfg.bus_reoptimize_interval == 0
        max_snaps = cfg.corridor_growth_lookback + 2
        for r in 1:grid.rows, c in 1:grid.cols
            p = grid.parcels[r, c]
            key = (r, c)
            if p.population > 0
                if haskey(pop_hist, key)
                    push!(pop_hist[key], p.population)
                    if length(pop_hist[key]) > max_snaps
                        deleteat!(pop_hist[key], 1:length(pop_hist[key]) - max_snaps)
                    end
                else
                    pop_hist[key] = [p.population]
                end
            elseif haskey(pop_hist, key)
                # Cell depopulated — record zero to reflect decline, then clean
                # up entirely once the whole history is zero (prevents stale data)
                push!(pop_hist[key], 0)
                if all(==(0), pop_hist[key])
                    delete!(pop_hist, key)
                elseif length(pop_hist[key]) > max_snaps
                    deleteat!(pop_hist[key], 1:length(pop_hist[key]) - max_snaps)
                end
            end
        end
    end
end
