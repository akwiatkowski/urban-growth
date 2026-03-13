"""
Agent decision-making: mode choice (car vs bus vs cycle vs walk) and utility evaluation.
"""

"""
    choose_commute_mode!(model, agent::Resident)

Agent selects transport mode based on actual travel time comparison.
Decision hierarchy:
1. Walk: if walk time < 15 min (~1.25 km on walk network)
2. Cycle: if cycle time < cycle_max_min (~30 min, ~7.5 km at 15 km/h e-bike)
   AND agent is willing to cycle (cycle_preference probability filter)
3. Bus: if transit_score > 0.3 at both home and work AND bus_time < car_time × 1.5
4. Car: otherwise

Cycling uses the walk network (all roads + paths) which naturally excludes
motorways. E-bike speed default 15 km/h (urban, with stops).

Why e-bike default: Poland's e-bike adoption is growing fast (GUS 2023: 12%
of new bike sales). For a forward-looking sustainability model, e-bike
represents the realistic ceiling for cycling mode share.
"""
function choose_commute_mode!(model, agent::Resident)
    cfg = model.config
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]
    d_km = agent.cached_commute_km

    # Walk: viable for short distances (< 15 min at 5 km/h ≈ 1.25 km road distance)
    walk_time = (d_km / 5.0) * 60.0
    if walk_time < 15.0
        agent.commute_mode = :walk
        return
    end

    # Cycle: viable for medium distances (< cycle_max_min at e-bike speed)
    # Uses walk network distance (d_km) — walk network includes all paths
    # cyclists would use. Cycling distance ≈ walk distance (same network).
    cycle_time = (d_km / cfg.cycle_speed_kmh) * 60.0
    if cycle_time < cfg.cycle_max_min
        # Only a fraction of population is willing to cycle (age, fitness, preference)
        # Use agent ID as deterministic seed to keep mode choice stable across steps
        if _is_cyclist(agent, cfg.cycle_preference)
            agent.commute_mode = :cycle
            return
        end
    end

    # Bus: check if both home and work have transit access
    if home.transit_score > 0.3 && work.transit_score > 0.3
        car_time = (d_km / 40.0) * 60.0

        # Estimate bus time (walk + wait + ride)
        walk_access = 2.0 * (0.3 / 5.0) * 60.0  # ~3.6 min per end
        avg_freq = _average_bus_frequency(model)
        wait_time = avg_freq > 0.0 ? (960.0 / avg_freq) / 2.0 : 30.0
        ride_time = (d_km / 25.0) * 60.0
        bus_time = walk_access + wait_time + ride_time

        # Agents accept bus if within 50% of car time (saves money)
        if bus_time < car_time * 1.5
            agent.commute_mode = :bus
            return
        end
    end

    # Train: check if agent is near a train station with external city connections
    if !isempty(cfg.external_cities) && _has_train_access(model, agent)
        # Check if any external city offers competitive train time
        for city in cfg.external_cities
            city.train_time_min === nothing && continue
            # Train is attractive if it's faster than or equal to car
            if city.train_time_min <= city.car_time_min
                agent.commute_mode = :train
                return
            end
        end
    end

    agent.commute_mode = :car
end

"""
    _has_train_access(model, agent::Resident) -> Bool

Check if agent's home zone is within ~1 km walk of a train station.
Uses MapFeatures point data for :train_station features.
"""
function _has_train_access(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    features = model.map_features

    for pf in features.points
        pf.feature_type == :train_station || continue
        d = haversine_km(home.center_lat, home.center_lon, pf.lat, pf.lon)
        d <= 1.0 && return true
    end
    return false
end

"""
    _is_cyclist(agent::Resident, preference::Float64) -> Bool

Deterministic check whether an agent is willing to cycle.
Uses a hash of the agent ID so the decision is stable across steps
(an agent doesn't flip between cycling and driving each quarter).
"""
function _is_cyclist(agent::Resident, preference::Float64)
    # Simple deterministic hash: agent ID modulo 1000 / 1000
    frac = (agent.id % 1000) / 1000.0
    return frac < preference
end
