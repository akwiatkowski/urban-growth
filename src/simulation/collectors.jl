"""
Data collection: population, ridership, land use mix, sprawl index.
Updates metrics_history in the model properties each step.
"""

"""
    collect_metrics!(model)

Compute and store current KPIs.
Uses fractional LandMix data for land use counts — a cell contributes
its RESIDENTIAL/SHOP fraction rather than a binary 1/0.
"""
function collect_metrics!(model)
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history

    # Population and mode split: single pass over all residents
    pop = 0
    total_commute = 0.0
    total_sat = 0.0
    mode_car = 0
    mode_bus = 0
    mode_walk = 0

    for a in allagents(model)
        a isa Resident || continue
        pop += 1
        total_commute += a.commute_time
        total_sat += a.satisfaction
        if a.commute_mode == :car
            mode_car += 1
        elseif a.commute_mode == :bus
            mode_bus += 1
        else  # :walk
            mode_walk += 1
        end
    end

    push!(history[:population], Float64(pop))
    avg_commute = pop > 0 ? total_commute / pop : 0.0
    push!(history[:avg_commute], avg_commute)

    # Transit ridership
    push!(history[:transit_ridership], transit.total_ridership)

    # Average satisfaction (already computed above)
    avg_sat = pop > 0 ? total_sat / pop : 0.0
    push!(history[:avg_satisfaction], avg_sat)

    # Mode split: fraction of residents using each mode
    push!(history[:mode_car], Float64(mode_car))
    push!(history[:mode_bus], Float64(mode_bus))
    push!(history[:mode_walk], Float64(mode_walk))

    # Sprawl index: fraction of developed land in outer ring (>3km from center)
    # Uses fractional LandMix: a cell is "developed" proportional to its
    # RESIDENTIAL + SHOP + WORK fractions
    outer_developed = 0.0
    outer_total = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        d = haversine_km(p.center_lat, p.center_lon,
                         model.config.center_lat, model.config.center_lon)
        if d > 3.0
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
end
