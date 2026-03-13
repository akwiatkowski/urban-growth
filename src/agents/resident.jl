"""
Resident agent behavior: commuting, satisfaction evaluation, and relocation decisions.
"""

"""
    compute_commute_distance!(model, agent::Resident)

Compute the shortest-path road distance from home to work using the OSM
drive graph. Caches the result in `agent.cached_commute_km` — only call
this on agent creation and relocation.

Falls back to haversine × 1.3 if graph routing fails (e.g., disconnected nodes).
"""
function compute_commute_distance!(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]

    # Straight-line distance as a baseline
    d_straight = haversine_km(home.center_lat, home.center_lon,
                              work.center_lat, work.center_lon)

    # Try graph-based distance on drive network
    osm_graph = model.osm_graph_drive
    d_graph = graph_distance_km(osm_graph, home.nearest_node, work.nearest_node)

    if isinf(d_graph) || d_graph < d_straight * 0.5
        # Fallback when graph routing fails or returns unrealistically short distance
        # (e.g. when home and work map to the same graph node but are in different cells).
        # Detour factor 1.3: Levinson & El-Geneidy (2009), J. Transport Geography
        d_km = d_straight * 1.3
    else
        d_km = d_graph
    end

    agent.cached_commute_km = d_km
end

"""
    compute_commute_time(model, agent::Resident) -> Float64

Compute commute time in minutes from cached road distance.
Uses mode-specific speeds:
- Car: 40 km/h (mixed urban/rural with stops and traffic)
- Bus: walk to stop + wait + ride + walk from stop
- Walk: 5 km/h

For bus, the total time includes:
  walk_to_stop (5 km/h, ~300m) + wait (headway/2) + ride (25 km/h) + walk_from_stop
"""
function compute_commute_time(model, agent::Resident)
    d_km = agent.cached_commute_km

    if agent.commute_mode == :car
        # 40 km/h average in mixed urban/rural
        return (d_km / 40.0) * 60.0
    elseif agent.commute_mode == :bus
        # Bus time = walk to stop + wait + ride + walk from stop
        # Average walk to stop: ~300m at 5 km/h = 3.6 min
        walk_time = 2.0 * (0.3 / 5.0) * 60.0  # both ends

        # Wait time: half the headway. Average frequency from active routes.
        avg_freq = _average_bus_frequency(model)
        # freq = trips/day, headway = minutes between trips
        # Assuming 16-hour operating day: headway = 960/freq minutes
        wait_time = avg_freq > 0.0 ? (960.0 / avg_freq) / 2.0 : 30.0

        # Ride: 25 km/h (lower than car due to stops)
        ride_time = (d_km / 25.0) * 60.0

        return walk_time + wait_time + ride_time
    else  # :walk
        return (d_km / 5.0) * 60.0
    end
end

"""
    _average_bus_frequency(model) -> Float64

Average frequency (trips/day) across active bus routes.
"""
function _average_bus_frequency(model)
    transit = model.transit
    active = filter(r -> r.active, transit.routes)
    isempty(active) && return 0.0
    return sum(r.frequency for r in active) / length(active)
end

"""
    compute_satisfaction(model, agent::Resident) -> Float64

Resident utility function:
  U = w_commute*(1 - t/90) + w_rent*(1 - rent/income) + w_green*green + w_service*service

- t: commute time in minutes; 90 min is the "misery threshold"
- rent: estimated from land value of home zone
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
    # Radius 4 cells × 50m = 200m physical radius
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

If satisfaction is below threshold and agent has been at location > 2 years,
probabilistically relocate to a better zone. Recomputes cached commute distance.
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
        score = -d_work + p.transit_score * 2.0 - p.land_value * 0.01
        if score > best_value
            best_value = score
            best_zone = (r, c)
        end
    end

    if best_zone != agent.home_zone
        old_zone = agent.home_zone
        grid.parcels[old_zone...].population -= 1
        grid.parcels[best_zone...].population += 1
        agent.home_zone = best_zone
        agent.years_at_location = 0

        # Recompute cached commute distance after relocation
        compute_commute_distance!(model, agent)

        # Move on the OSM graph to the new zone's nearest node
        new_node = grid.parcels[best_zone...].nearest_node
        if new_node > 0
            move_agent!(agent, OSM.nearest_road(new_node, model), model)
        end
    end
end
