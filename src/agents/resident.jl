"""
Resident agent behavior: commuting, satisfaction evaluation, and relocation decisions.
"""

"""
    compute_commute_time(model, agent::Resident) -> Float64

Estimate commute time in minutes from home to work zone via the road network.
Uses the OSM graph shortest path distance and assumes:
- Car: average 40 km/h in mixed urban/rural (includes stops, traffic)
- Bus: average 25 km/h (includes stop dwell time)
- Walk: average 5 km/h
"""
function compute_commute_time(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]

    # Straight-line distance as proxy (graph routing done only for bus optimization)
    d_km = haversine_km(home.center_lat, home.center_lon,
                        work.center_lat, work.center_lon)

    # Road network detour factor: roads are ~1.3x straight-line in this area
    # Source: Levinson & El-Geneidy (2009), J. Transport Geography, typical range 1.2-1.4
    d_road_km = d_km * 1.3

    speed_kmh = if agent.commute_mode == :car
        40.0
    elseif agent.commute_mode == :bus
        25.0  # lower due to stops and waiting time
    else  # :walk
        5.0
    end

    return (d_road_km / speed_kmh) * 60.0  # convert hours to minutes
end

"""
    compute_satisfaction(model, agent::Resident) -> Float64

Resident utility function:
  U = w_commute*(1 - t/90) + w_rent*(1 - rent/income) + w_green*green + w_service*service

- t: commute time in minutes; 90 min is the "misery threshold"
- rent: estimated from land value of home zone (proxy: land_value * 2.0 for monthly rent)
- green: sum of PARK + FARMLAND fractions in neighborhood (fractional from LandMix)
- service: sum of SHOP fractions in neighborhood (fractional from LandMix)
"""
function compute_satisfaction(model, agent::Resident)
    cfg = model.config
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]

    # Commute component (capped so it doesn't go negative)
    t = agent.commute_time
    commute_util = max(0.0, 1.0 - t / 90.0)

    # Rent/income: land_value as proxy for rent per m² * typical apartment ~50m²
    monthly_rent = home.land_value * 50.0 * 0.01  # 1% of property value per month
    rent_util = max(0.0, 1.0 - monthly_rent / agent.income)

    # Green and service access from LandMix fractions in neighborhood
    # Radius 4 cells × 50m = 200m physical radius (same as old 2-cell × 200m)
    green_sum = 0.0
    service_sum = 0.0
    total_count = 0
    hr, hc = agent.home_zone
    for dr in -4:4, dc in -4:4
        nr, nc = hr + dr, hc + dc
        if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
            mix = grid.parcels[nr, nc].land_mix
            green_sum += fraction(mix, PARK) + fraction(mix, FARMLAND)
            service_sum += fraction(mix, SHOP)
            total_count += 1
        end
    end
    # Average fractional green/service across neighborhood cells
    green_access = total_count > 0 ? green_sum / total_count : 0.0
    service_access = total_count > 0 ? service_sum / total_count : 0.0

    U = cfg.w_commute * commute_util +
        cfg.w_rent * rent_util +
        cfg.w_green * green_access +
        cfg.w_service * service_access

    return clamp(U, 0.0, 1.0)
end

"""
    maybe_relocate!(model, agent::Resident)

If satisfaction is below threshold and agent has been at location > 2 years (8 steps),
probabilistically relocate to a better zone.
"""
function maybe_relocate!(model, agent::Resident)
    cfg = model.config

    agent.satisfaction > cfg.satisfaction_threshold && return
    agent.years_at_location < 2 && return
    rand() > cfg.relocation_rate && return

    grid = model.zone_grid

    # Find a better zone: sample random residential zones and pick the best
    best_value = -Inf
    best_zone = agent.home_zone
    for _ in 1:10
        r = rand(1:grid.rows)
        c = rand(1:grid.cols)
        p = grid.parcels[r, c]
        has_use(p.land_mix, RESIDENTIAL) || continue

        # Score: proximity to work, reasonable land value
        d_work = haversine_km(p.center_lat, p.center_lon,
                              grid.parcels[agent.work_zone...].center_lat,
                              grid.parcels[agent.work_zone...].center_lon)
        # Prefer closer to work, lower rent, some transit access
        score = -d_work + p.transit_score * 2.0 - p.land_value * 0.01
        if score > best_value
            best_value = score
            best_zone = (r, c)
        end
    end

    if best_zone != agent.home_zone
        # Move agent
        old_zone = agent.home_zone
        grid.parcels[old_zone...].population -= 1
        grid.parcels[best_zone...].population += 1
        agent.home_zone = best_zone
        agent.years_at_location = 0

        # Move on the OSM graph to the new zone's nearest node
        new_node = grid.parcels[best_zone...].nearest_node
        if new_node > 0
            move_agent!(agent, OSM.nearest_road(new_node, model), model)
        end
    end
end
