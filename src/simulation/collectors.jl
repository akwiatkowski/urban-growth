"""
Data collection: population, ridership, land use mix, sprawl index.
Updates metrics_history in the model properties each step.
"""

"""
    collect_metrics!(model)

Compute and store current KPIs.
"""
function collect_metrics!(model)
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history

    # Population: count of Resident agents
    pop = count(a -> a isa Resident, allagents(model))
    push!(history[:population], Float64(pop))

    # Average commute time
    commute_times = [a.commute_time for a in allagents(model) if a isa Resident]
    avg_commute = isempty(commute_times) ? 0.0 : sum(commute_times) / length(commute_times)
    push!(history[:avg_commute], avg_commute)

    # Transit ridership
    push!(history[:transit_ridership], transit.total_ridership)

    # Average satisfaction
    sats = [a.satisfaction for a in allagents(model) if a isa Resident]
    avg_sat = isempty(sats) ? 0.0 : sum(sats) / length(sats)
    push!(history[:avg_satisfaction], avg_sat)

    # Sprawl index: fraction of developed land in outer ring (>3km from center)
    outer_developed = 0
    outer_total = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        d = haversine_km(p.center_lat, p.center_lon,
                         model.config.center_lat, model.config.center_lon)
        if d > 3.0
            outer_total += 1
            if p.land_use in (RESIDENTIAL, COMMERCIAL, INDUSTRIAL)
                outer_developed += 1
            end
        end
    end
    sprawl = outer_total > 0 ? outer_developed / outer_total : 0.0
    push!(history[:sprawl_index], sprawl)

    # Land use counts
    res_count = count(p -> p.land_use == RESIDENTIAL, grid.parcels)
    com_count = count(p -> p.land_use == COMMERCIAL, grid.parcels)
    push!(history[:residential_zones], Float64(res_count))
    push!(history[:commercial_zones], Float64(com_count))

    # Active bus routes
    push!(history[:bus_routes_active], Float64(count(r -> r.active, transit.routes)))
end
