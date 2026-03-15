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
    # Track previous mode for stability computation
    agent.prev_commute_mode = agent.commute_mode

    cfg = model.config
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]
    d_km = agent.cached_commute_km

    vot = cfg.vot_pln_per_min          # PLN per minute of travel time
    ivt_m = cfg.ivt_multiplier_transit  # transit time discount factor

    # ── Walk ────────────────────────────────────────────────────────────────
    walk_time = (d_km / cfg.walk_speed_kmh) * 60.0
    walk_feasible = walk_time < cfg.walk_max_min
    gc_walk = walk_feasible ? vot * walk_time : Inf  # zero monetary cost

    # ── Cycle ───────────────────────────────────────────────────────────────
    # Phase 20D: type-specific cycling preference (retirees 0%, young pro 60%, etc.)
    cycle_time = (d_km / cfg.cycle_speed_kmh) * 60.0
    cycle_pref = _type_cycle_preference(agent, cfg)
    cycle_feasible = cycle_time < cfg.cycle_max_min && _is_cyclist(agent, cycle_pref)
    gc_cycle = cycle_feasible ? vot * cycle_time + cfg.cycle_cost_per_km * d_km * 2.0 : Inf

    # ── Bus ─────────────────────────────────────────────────────────────────
    gc_bus = Inf
    # Try transit graph first (supports transfers)
    tg = model.transit_graph
    transit_result = nothing  # cache for _record_bus_usage!
    if !isempty(tg.stop_ids)
        transit_result = transit_travel_time(model, agent.home_zone, agent.work_zone)
        if transit_result !== nothing
            # Transit graph gives total time including walk access + transfers.
            # Transfer penalty is already included in transit graph edge weights
            # (added per walking transfer edge in build_transit_graph).
            bus_time = transit_result.time_min
            # Add wait time for first boarding (half-headway at peak)
            # Uses cached per-step value instead of recomputing for each agent
            avg_peak = model.cached_avg_peak_freq
            wait_time = avg_peak > 0.0 ? (60.0 / avg_peak) / 2.0 : 15.0
            bus_time += wait_time
            gc_bus = vot * ivt_m * bus_time + cfg.bus_cost_per_trip
        end
    elseif home.transit_score > 0.2 && work.transit_score > 0.2
        # Fallback: simple estimate when transit graph not yet built
        bus_time = _compute_bus_time(d_km, model.cached_avg_peak_freq, cfg)
        gc_bus = vot * ivt_m * bus_time + cfg.bus_cost_per_trip
    end

    # ── Train ───────────────────────────────────────────────────────────────
    gc_train = Inf
    if !isempty(cfg.external_cities) && home.has_train_access
        for city in cfg.external_cities
            city.train_time_min === nothing && continue
            train_time = cfg.walk_to_train_min + cfg.train_wait_min + city.train_time_min
            gc_candidate = vot * ivt_m * train_time + cfg.train_cost_per_trip
            gc_train = min(gc_train, gc_candidate)
        end
    end

    # ── Car (always feasible) ───────────────────────────────────────────────
    # Apply BPR congestion multiplier to car travel time (Phase 12A)
    cong_mult = _car_congestion_mult(model, agent)
    car_time = (d_km / cfg.car_speed_kmh) * 60.0 * cong_mult + cfg.car_parking_min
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

    # Record bus boarding/alighting for stop-level tracking.
    # Pass cached transit result to avoid a second transit_travel_time call.
    if best_mode == :bus
        _record_bus_usage!(model, agent, transit_result)
    end
end

"""
    _record_bus_usage!(model, agent::Resident, result)

Increment boarding/alighting counters on the transit stops used by this agent.
Uses the cached transit_travel_time result from choose_commute_mode! (no second Dijkstra).
Uses stop_lookup Dict for O(1) stop finding instead of scanning all routes.
Increments by agent.weight for correct weighted population tracking.
"""
function _record_bus_usage!(model, agent::Resident, result)
    result === nothing && return

    w = agent.weight
    lookup = model.stop_lookup

    # O(1) lookup instead of scanning all routes
    board_stops = get(lookup, result.board_stop_id, nothing)
    if board_stops !== nothing
        for stop in board_stops
            stop.daily_boardings += w
        end
    end

    alight_stops = get(lookup, result.alight_stop_id, nothing)
    if alight_stops !== nothing
        for stop in alight_stops
            stop.daily_alightings += w
        end
    end
end

"""
    _has_train_access(model, agent::Resident) -> Bool

Check if agent's home zone is within `train_access_km` walk of a train station.
Uses MapFeatures point data for :train_station features.
"""
function _has_train_access(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    features = model.map_features
    max_d = model.config.train_access_km

    for pf in features.points
        pf.feature_type == :train_station || continue
        d = haversine_km(home.center_lat, home.center_lon, pf.lat, pf.lon)
        d <= max_d && return true
    end
    return false
end

"""
    _is_cyclist(agent::Resident, preference::Float64) -> Bool

Deterministic check whether an agent is willing to cycle.
Uses a hash of the agent ID so the decision is stable across steps
(an agent doesn't flip between cycling and driving each quarter).

Phase 20D: type-specific cycling rates override the global preference.
Retirees cannot cycle (0%), young professionals cycle at 60%, etc.
"""
function _is_cyclist(agent::Resident, preference::Float64)
    # Simple deterministic hash: agent ID modulo 1000 / 1000
    frac = (agent.id % 1000) / 1000.0
    return frac < preference
end

"""
    _type_cycle_preference(agent::Resident, cfg::SimConfig) -> Float64

Return the cycling willingness threshold for this agent's household type.
Falls back to global `cycle_preference` for unknown types.
"""
function _type_cycle_preference(agent::Resident, cfg::SimConfig)::Float64
    ht = agent.household_type
    if ht == :young_professional
        return cfg.demo_cycle_pref_young_professional
    elseif ht == :family
        return cfg.demo_cycle_pref_family
    elseif ht == :couple
        return cfg.demo_cycle_pref_couple
    elseif ht == :retiree
        return cfg.demo_cycle_pref_retiree
    else
        return cfg.cycle_preference
    end
end
