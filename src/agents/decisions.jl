"""
Agent decision-making: generalized cost mode choice.

Mode choice uses generalized cost (GC) — a weighted sum of time cost and monetary
cost — from transport economics. Agent chooses the feasible mode with lowest GC.

    GC = VOT × perceived_time + monetary_cost

Key insight: bus is much cheaper than car (~2.50 vs ~11.50 PLN per trip for 5 km),
and transit passengers value their time lower than car drivers because they can
read, rest, or use their phone instead of actively driving (IVT multiplier 0.85).

Sources:
- Kłos-Adamkiewicz (2021) "Generalized Cost of Daily Trips" — VOT 34.38 PLN/hr
- Litman (2023) "Travel Time Costs", VTPI — transit passenger vs driver time value
- Small & Verhoef (2007) "The Economics of Urban Transportation" — framework
"""

"""
    choose_commute_mode!(model, agent::Resident)

Select transport mode by computing generalized cost for each feasible mode
and choosing the minimum.

Feasibility constraints:
- Walk: commute < 15 min (~1.25 km)
- Cycle: commute < cycle_max_min AND agent is willing cyclist (deterministic filter)
- Bus: transit_score > 0.2 at both home and work zones
- Train: agent within 1 km of station, external city has train connection
- Car: always feasible (fallback)

Generalized cost:
- GC = VOT × perceived_time + monetary_cost
- Transit time discounted by ivt_multiplier (0.85) — passengers can be productive
- Car includes parking time + per-km cost (fuel, depreciation, insurance, maintenance)
- Bus uses amortized monthly pass cost
"""
function choose_commute_mode!(model, agent::Resident)
    cfg = model.config
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]
    d_km = agent.cached_commute_km

    vot = cfg.vot_pln_per_min          # PLN per minute of travel time
    ivt_m = cfg.ivt_multiplier_transit  # transit time discount factor

    # ── Walk ────────────────────────────────────────────────────────────────
    walk_time = (d_km / 5.0) * 60.0  # 5 km/h walking speed
    walk_feasible = walk_time < 15.0
    gc_walk = walk_feasible ? vot * walk_time : Inf  # zero monetary cost

    # ── Cycle ───────────────────────────────────────────────────────────────
    cycle_time = (d_km / cfg.cycle_speed_kmh) * 60.0
    cycle_feasible = cycle_time < cfg.cycle_max_min && _is_cyclist(agent, cfg.cycle_preference)
    gc_cycle = cycle_feasible ? vot * cycle_time + cfg.cycle_cost_per_km * d_km * 2.0 : Inf

    # ── Bus ─────────────────────────────────────────────────────────────────
    gc_bus = Inf
    if home.transit_score > 0.2 && work.transit_score > 0.2
        # Walk to/from stop: ~300m each end at 5 km/h = 3.6 min each
        walk_access = 2.0 * (0.3 / 5.0) * 60.0
        # Wait: half-headway. headway = operating_day / frequency
        avg_freq = _average_bus_frequency(model)
        wait_time = avg_freq > 0.0 ? (960.0 / avg_freq) / 2.0 : 30.0
        # Ride: 25 km/h (lower than car due to stops and detours)
        ride_time = (d_km / 25.0) * 60.0
        bus_time = walk_access + wait_time + ride_time

        # Transit time discounted by IVT multiplier (passengers can be productive)
        gc_bus = vot * ivt_m * bus_time + cfg.bus_cost_per_trip
    end

    # ── Train ───────────────────────────────────────────────────────────────
    gc_train = Inf
    if !isempty(cfg.external_cities) && _has_train_access(model, agent)
        for city in cfg.external_cities
            city.train_time_min === nothing && continue
            # Train time: walk to station (12 min) + wait (15 min) + ride
            train_time = 12.0 + 15.0 + city.train_time_min
            gc_candidate = vot * ivt_m * train_time + cfg.train_cost_per_trip
            gc_train = min(gc_train, gc_candidate)
        end
    end

    # ── Car (always feasible) ───────────────────────────────────────────────
    car_time = (d_km / cfg.car_speed_kmh) * 60.0 + cfg.car_parking_min
    gc_car = vot * car_time + cfg.car_cost_per_km * d_km * 2.0

    # ── Choose minimum generalized cost ─────────────────────────────────────
    best_gc = gc_car
    best_mode = :car

    if gc_bus < best_gc
        best_gc = gc_bus
        best_mode = :bus
    end
    if gc_train < best_gc
        best_gc = gc_train
        best_mode = :train
    end
    if gc_cycle < best_gc
        best_gc = gc_cycle
        best_mode = :cycle
    end
    if gc_walk < best_gc
        best_gc = gc_walk
        best_mode = :walk
    end

    agent.commute_mode = best_mode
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
