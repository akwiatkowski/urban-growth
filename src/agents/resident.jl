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
- Cycle: e-bike speed from config (default 15 km/h)
- Bus: walk to stop + wait + ride + walk from stop
- Walk: 5 km/h

For bus, the total time includes:
  walk_to_stop (5 km/h, ~300m) + wait (headway/2) + ride (25 km/h) + walk_from_stop
"""
function compute_commute_time(model, agent::Resident)
    cfg = model.config
    d_km = agent.cached_commute_km

    if agent.commute_mode == :train
        # Train commute: walk to station + wait + ride
        walk_time = cfg.walk_to_train_min
        wait_time = cfg.train_wait_min
        # Ride: use the shortest external city train time from config
        ride_time = 30.0  # default fallback
        for city in cfg.external_cities
            city.train_time_min === nothing && continue
            ride_time = min(ride_time, city.train_time_min)
        end
        return walk_time + wait_time + ride_time
    elseif agent.commute_mode == :car
        # Apply congestion multiplier to car travel time (Phase 12A)
        cong_mult = _car_congestion_mult(model, agent)
        return (d_km / cfg.car_speed_kmh) * 60.0 * cong_mult + cfg.car_parking_min
    elseif agent.commute_mode == :cycle
        return (d_km / cfg.cycle_speed_kmh) * 60.0
    elseif agent.commute_mode == :bus
        # Use cached per-zone walk distance and cached peak frequency (Part 2A/2B)
        walk_km = get(model.cached_stop_walk_km, agent.home_zone, cfg.walk_to_stop_km)
        return _compute_bus_time(d_km, model.cached_avg_peak_freq, cfg;
                                 walk_to_stop_km=walk_km)
    else  # :walk
        return (d_km / cfg.walk_speed_kmh) * 60.0
    end
end

"""
    _compute_bus_time(d_km, avg_peak_freq, cfg; walk_to_stop_km=nothing) -> Float64

Shared bus commute time computation used by both `compute_commute_time`
and `choose_commute_mode!`. Includes walk access (both ends), wait (half-headway),
and ride time.

If `walk_to_stop_km` is provided, uses actual network walk distance from
walking shed data instead of the flat config default (300m).
"""
function _compute_bus_time(d_km::Float64, avg_peak_freq::Float64, cfg::SimConfig;
                           walk_to_stop_km::Union{Float64, Nothing}=nothing)
    # Walk to/from stop: use actual distance if available, else config default
    walk_km = walk_to_stop_km !== nothing ? walk_to_stop_km : cfg.walk_to_stop_km
    walk_time = 2.0 * (walk_km / cfg.walk_speed_kmh) * 60.0

    # Wait time: half the headway during peak hours
    wait_time = avg_peak_freq > 0.0 ? (60.0 / avg_peak_freq) / 2.0 : 30.0

    # Ride: bus in-vehicle speed (lower than car due to stops)
    ride_time = (d_km / cfg.bus_ride_speed_kmh) * 60.0

    return walk_time + wait_time + ride_time
end

"""
    _nearest_stop_walk_km(model, zone) -> Float64

Find the minimum walk distance (km) from a grid cell to any transit stop
using walking shed data. Falls back to config default if no shed covers the zone.
"""
function _nearest_stop_walk_km(model, zone::Tuple{Int,Int})
    sheds = model.walking_sheds
    isempty(sheds) && return model.config.walk_to_stop_km

    best_km = Inf
    for (node_id, shed_cells) in sheds
        node_id < 0 && continue  # skip train station sheds
        d = get(shed_cells, zone, nothing)
        d !== nothing && d < best_km && (best_km = d)
    end

    return isinf(best_km) ? model.config.walk_to_stop_km : best_km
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
    _average_peak_frequency(model) -> Float64

Average peak frequency (trips/hr) across active bus routes.
Used for commute time wait calculation — commuters travel during peak hours.
"""
function _average_peak_frequency(model)
    transit = model.transit
    active = filter(r -> r.active, transit.routes)
    isempty(active) && return 0.0
    avg_peak = sum(r.peak_frequency for r in active) / length(active)
    # If peak frequencies are zero (old data), fall back to daily freq / operating hours
    avg_peak > 0.0 && return avg_peak
    avg_daily = sum(r.frequency for r in active) / length(active)
    return avg_daily / model.config.bus_operating_hours
end

"""
    compute_satisfaction(model, agent::Resident) -> Float64

Resident utility function:
  U = w_commute*(1 - t/90) + w_rent*(1 - rent/income) + w_green*green
    + w_service*service + w_school*school + w_density*density_comfort

- t: commute time in minutes; 90 min is the "misery threshold"
- rent: estimated from land value of home zone
- green: sum of PARK + FARMLAND fractions in neighborhood (fractional from LandMix)
- service: sum of SHOP fractions in neighborhood (fractional from LandMix)
- school_proximity: 1 - clamp(d_nearest_school / 3 km, 0, 1) — opt-in via w_school > 0
- density_comfort: 1 - occupancy, softened by park proximity (Phase 16)

All weights are renormalized to sum to 1.0.
"""
function compute_satisfaction(model, agent::Resident)
    cfg = model.config
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]

    # Commute component (capped so it doesn't go negative)
    t = agent.commute_time
    commute_util = max(0.0, 1.0 - t / cfg.commute_misery_min)

    # Rent/income: land_value as proxy for rent per m² * typical apartment ~50m²
    monthly_rent = home.land_value * 50.0 * 0.01  # 1% of property value per month
    rent_util = max(0.0, 1.0 - monthly_rent / agent.income)

    # Green and service access from pre-computed neighborhood stats (Phase 12D)
    green_access = home.nearby_green_frac
    service_access = home.nearby_service_frac

    # School proximity (opt-in via w_school > 0, pre-computed in Phase 12C)
    # Phase 20D: families always use school proximity (w=0.15) even if global w_school=0
    school_weight = agent.household_type == :family ? max(cfg.w_school, 0.15) : cfg.w_school
    school_util = school_weight > 0.0 ? home.school_proximity : 0.0

    # Density comfort: high occupancy reduces satisfaction (Phase 16)
    # Parks near home soften the crowding discomfort (McCord et al. 2014)
    occupancy = home.capacity > 0 ? home.population / home.capacity : 0.5
    density_comfort = max(0.0, 1.0 - clamp(occupancy, 0.0, 1.5))
    if green_access > cfg.green_crowd_threshold
        density_comfort = density_comfort + (1.0 - density_comfort) * cfg.green_crowd_relief
    end

    # Compute weighted utility — renormalize weights including w_density
    # Phase 20D: use type-specific school_weight for families
    w_total = cfg.w_commute + cfg.w_rent + cfg.w_green + cfg.w_service +
              school_weight + cfg.w_density
    if w_total > 0.0
        U = (cfg.w_commute * commute_util +
             cfg.w_rent * rent_util +
             cfg.w_green * green_access +
             cfg.w_service * service_access +
             school_weight * school_util +
             cfg.w_density * density_comfort) / w_total
    else
        U = 0.5
    end

    # Phase 20D: Retiree walkability bonus — transit, green space, and services
    # matter more for retirees who don't drive. Applied as a small additive bonus.
    if agent.household_type == :retiree
        walkability = home.transit_score * 0.5 + green_access * 0.3 + service_access * 0.2
        U += 0.10 * walkability
    end

    return clamp(U, 0.0, 1.0)
end

"""
    _school_proximity_utility(home_parcel, features::MapFeatures, school_max_km) -> Float64

School proximity utility: 1 - clamp(d_nearest_school_km / school_max_km, 0, 1).
Returns 1.0 if a school is at the parcel location, 0.0 if beyond threshold.
"""
function _school_proximity_utility(home_parcel, features::MapFeatures,
                                    school_max_km::Float64=3.0)
    d_min_km = school_max_km

    for pf in features.points
        (pf.feature_type == :school || pf.feature_type == :kindergarten) || continue
        d = haversine_km(home_parcel.center_lat, home_parcel.center_lon,
                         pf.lat, pf.lon)
        d < d_min_km && (d_min_km = d)
    end

    return 1.0 - clamp(d_min_km / school_max_km, 0.0, 1.0)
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

    # Phase 20D: type-specific relocation rates (families very stable, young pro mobile)
    reloc_rate = _type_relocation_rate(agent, cfg)
    rand() > reloc_rate && return

    grid = model.zone_grid
    rng_reloc = abmrng(model)

    # Use settlement-weighted search: sample from cached eligible cells
    # with work proximity bonus per-agent
    eligible = model.settlement_eligible
    base_weights = model.settlement_weights
    best_zone = agent.home_zone

    if !isempty(eligible) && !isempty(base_weights)
        # Compute work proximity bonus for top candidates
        work_parcel = grid.parcels[agent.work_zone...]
        n_candidates = min(20, length(eligible))

        # Sample candidates weighted by base settlement attractiveness
        candidate_indices = Int[]
        candidate_scores = Float64[]
        for _ in 1:n_candidates
            idx = sample_weighted(rng_reloc, base_weights)
            (r, c) = eligible[idx]
            p = grid.parcels[r, c]

            # Skip if at capacity
            p.population >= p.capacity && continue

            # Settlement weight + work proximity bonus
            d_work = haversine_km(p.center_lat, p.center_lon,
                                  work_parcel.center_lat, work_parcel.center_lon)
            work_bonus = 1.0 / (1.0 + d_work)
            score = base_weights[idx] + 0.3 * work_bonus

            push!(candidate_indices, idx)
            push!(candidate_scores, score)
        end

        if !isempty(candidate_scores)
            # Normalize scores and sample
            total_s = sum(candidate_scores)
            if total_s > 0.0
                candidate_scores ./= total_s
            end
            pick = sample_weighted(rng_reloc, candidate_scores)
            best_zone = eligible[candidate_indices[pick]]
        end
    else
        # Fallback: sample random residential zones (original behavior)
        best_value = -Inf
        for _ in 1:10
            r = rand(1:grid.rows)
            c = rand(1:grid.cols)
            p = grid.parcels[r, c]
            has_use(p.land_mix, RESIDENTIAL) || continue
            p.population < p.capacity || continue

            d_work = haversine_km(p.center_lat, p.center_lon,
                                  grid.parcels[agent.work_zone...].center_lat,
                                  grid.parcels[agent.work_zone...].center_lon)
            score = -d_work + p.transit_score * 2.0 - p.land_value * 0.01
            if cfg.w_school > 0.0
                score += p.school_proximity * 2.0
            end
            if score > best_value
                best_value = score
                best_zone = (r, c)
            end
        end
    end

    if best_zone != agent.home_zone
        old_zone = agent.home_zone
        pop_delta = round(Int, agent.weight)
        grid.parcels[old_zone...].population -= pop_delta
        grid.parcels[best_zone...].population += pop_delta
        agent.home_zone = best_zone
        agent.years_at_location = 0

        # Recompute cached commute distance after relocation
        compute_commute_distance!(model, agent)

        # Move on the OSM graph to the new zone's nearest node
        new_parcel = grid.parcels[best_zone...]
        if new_parcel.nearest_node > 0
            move_agent!(agent, OSM.nearest_road((new_parcel.center_lat, new_parcel.center_lon), model), model)
        end
    end
end

"""
    _type_relocation_rate(agent::Resident, cfg::SimConfig) -> Float64

Type-specific relocation rate. Families relocate rarely (stable schools/community),
young professionals move often (career-driven).
"""
function _type_relocation_rate(agent::Resident, cfg::SimConfig)::Float64
    ht = agent.household_type
    if ht == :young_professional
        return cfg.demo_reloc_rate_young_professional
    elseif ht == :family
        return cfg.demo_reloc_rate_family
    elseif ht == :couple
        return cfg.demo_reloc_rate_couple
    elseif ht == :retiree
        return cfg.demo_reloc_rate_retiree
    else
        return cfg.relocation_rate
    end
end

"""
    _car_congestion_mult(model, agent::Resident) -> Float64

Look up the BPR congestion multiplier for car travel based on agent's home zone.
Returns 1.0 (free flow) if congestion model is not initialized.
"""
function _car_congestion_mult(model, agent::Resident)
    cong = model.congestion
    cong === nothing && return 1.0
    home = model.zone_grid.parcels[agent.home_zone...]
    return congestion_multiplier(cong, home.distance_to_center_km)
end
