"""
Two-phase bus route optimizer with per-stop modification memory.

Phase 1 (bootstrap, cycle 1): Generate all candidate routes, select best
non-overlapping set via MILP. This fills the network with diverse routes.

Phase 2 (incremental, cycle 2+): Small, frequent improvements:
- Evaluate previous stop modification — revert if per-stop ridership dropped
- Modify ONE route with ONE small change (add/move/remove 1-2 stops)
- Try adding ONE new route if budget allows and catchment overlap <50%
- Optimize frequencies via MILP (route structure is fixed)

Per-stop memory: before moving/adding/removing a stop, store the stop's
position and ridership. After 2 cycles, compare and revert if worse.
"""

using JuMP, HiGHS

"""
    compute_dynamic_budget!(model)

Recompute bus_budget from the dynamic formula if enabled:
  budget = base + per_capita × grid_pop + per_passenger × daily_ridership

Uses grid population (real-world count from OSM buildings, not agent count)
for a more realistic and forward-looking planning figure.
"""
function compute_dynamic_budget!(model)
    cfg = model.config
    cfg.bus_budget_dynamic || return

    # Municipal budget model (Phase 20B) — tax-based transit funding.
    # Takes priority over the simple per-capita formula when enabled.
    if cfg.municipal_budget_enabled
        update_transit_budget!(model)
        return
    end

    # Grid population: sum of all parcel populations (from OSM building data)
    grid = model.zone_grid
    pop = sum(grid.parcels[r, c].population for r in 1:grid.rows, c in 1:grid.cols)

    # Daily ridership: sum of boardings across all active routes
    daily_ridership = sum(
        s.daily_boardings for r in model.transit.routes if r.active
        for s in r.stops; init=0.0)

    old_budget = cfg.bus_budget
    cfg.bus_budget = cfg.bus_budget_base +
                     cfg.bus_budget_per_capita * pop +
                     cfg.bus_budget_per_passenger * daily_ridership

    @info "Dynamic budget computed" population=pop daily_ridership=round(daily_ridership, digits=0) budget=round(cfg.bus_budget, digits=0) delta=round(cfg.bus_budget - old_budget, digits=0)
end

"""
    optimize_routes!(model)

Two-phase route optimizer.

Cycle 1 (bootstrap): MILP selects best non-overlapping route set from
all generated candidates (loop, feeder, radial). Overlap constraint:
routes with >50% Jaccard similarity can't both be active.

Cycle 2+ (incremental): One small modification per cycle to one route,
evaluated after 2 cycles. MILP only optimizes frequencies.
"""
function optimize_routes!(model)::Bool
    cfg = model.config
    transit = model.transit

    # Recompute budget from dynamic formula before optimization
    compute_dynamic_budget!(model)

    # Snapshot route structure before optimization to detect changes
    old_route_hashes = UInt64[]
    for r in transit.routes
        r.active || continue
        # Hash route by stop node IDs — detects additions, removals, reorderings
        push!(old_route_hashes, hash(Tuple(s.node_id for s in r.stops)))
    end
    old_n_active = length(old_route_hashes)

    # Capture observed ridership for all routes
    for route in transit.routes
        route.active || continue
        route.observed_ridership = sum(
            s.daily_boardings + s.daily_alightings for s in route.stops; init=0.0)
    end
    transit.optimization_count += 1

    if transit.optimization_count == 1
        # ── Phase 1: Bootstrap — fill network with diverse routes ──────
        _bootstrap_routes!(model)
        # Merge stub routes (≤3 stops) into longer neighbours
        _merge_short_routes!(model)
    else
        # ── Phase 2: Incremental evolution ─────────────────────────────
        _evaluate_previous_modification!(transit)
        _modify_one_route!(model)
        _try_add_new_route!(model)
        _remove_dead_routes!(transit)
        # Merge any short routes created by dead-stop removal
        _merge_short_routes!(model)
        _optimize_frequencies!(model)
    end

    # ── Phase 3: Growth corridor management (separate budget) ─────────
    # Runs every cycle: graduate successful corridors, remove stagnant ones,
    # create new corridors to growing villages outside transit coverage.
    _update_corridor_routes!(model)

    update_transit_scores!(model)

    # Detect if routes actually changed (structure, not just frequencies)
    new_route_hashes = UInt64[]
    for r in transit.routes
        r.active || continue
        push!(new_route_hashes, hash(Tuple(s.node_id for s in r.stops)))
    end
    routes_changed = sort(new_route_hashes) != sort(old_route_hashes)

    n_active = count(r -> r.active, transit.routes)
    total_obs = sum(r.observed_ridership for r in transit.routes if r.active; init=0.0)
    @info "Route optimization complete" cycle=transit.optimization_count active=n_active total_observed_ridership=round(total_obs, digits=0) routes_changed=routes_changed

    # Clear SSSP cache after route optimization (graph weights unchanged but
    # we want fresh state for next optimization cycle)
    clear_sssp_cache!()

    return routes_changed
end

# ══════════════════════════════════════════════════════════════════════════════
# Phase 1: Bootstrap — MILP route selection with overlap constraints
# ══════════════════════════════════════════════════════════════════════════════

"""
    _bootstrap_routes!(model)

First optimization cycle: generate all candidate routes, select best
non-overlapping set via MILP with binary selection variables.

Overlap constraint: for each pair of candidates with Jaccard >0.5,
at most one can be selected. This prevents duplicate/parallel routes.
"""
function _bootstrap_routes!(model)
    cfg = model.config
    transit = model.transit

    # Generate all candidate types
    loop_candidates = generate_candidate_routes(model)
    feeder_candidates = generate_feeder_routes(model)
    radial_candidates = generate_radial_routes(model)
    candidates = vcat(loop_candidates, feeder_candidates, radial_candidates)
    isempty(candidates) && return

    # Merge nearby stops across all candidates
    _merge_nearby_stops!(candidates, model.map_features)

    n = length(candidates)
    coverage = Float64[r.ridership for r in candidates]
    costs = Float64[r.cost_per_trip for r in candidates]

    # Feeder route bonus for train station connectivity
    if !isempty(cfg.external_cities)
        train_jobs = sum(c.jobs for c in cfg.external_cities if c.train_time_min !== nothing; init=0)
        bonus = 1.0 + train_jobs / 100_000
        for r in 1:n
            candidates[r].route_type == :feeder && (coverage[r] *= bonus)
        end
    end

    # Pre-compute pairwise overlap for constraints.
    # Two metrics: Jaccard on stops (catches shared stops) and Szymkiewicz-Simpson
    # on path edges (catches routes sharing long road segments with different stops).
    overlapping_pairs = Tuple{Int, Int}[]
    for i in 1:n, j in (i + 1):n
        jac = _route_jaccard(candidates[i], candidates[j])
        path_ovl = _path_overlap(candidates[i], candidates[j])
        if jac > cfg.max_route_jaccard || path_ovl > cfg.max_path_overlap
            push!(overlapping_pairs, (i, j))
        end
    end

    m = Model(HiGHS.Optimizer)
    set_silent(m)

    @variable(m, x[1:n], Bin)           # route selection
    @variable(m, fp[1:n] >= 0)          # peak frequency (trips/hr)
    @variable(m, fo[1:n] >= 0)          # off-peak frequency (trips/hr)

    cost_weight = 0.01
    @objective(m, Max,
        sum(coverage[r] * x[r] for r in 1:n) -
        cost_weight * sum(costs[r] * (fp[r] * cfg.peak_hours + fo[r] * cfg.offpeak_hours) for r in 1:n)
    )

    # Budget constraint (regular routes use total minus corridor reservation)
    regular_budget = cfg.bus_budget * (1.0 - cfg.corridor_budget_fraction)
    @constraint(m, sum(costs[r] * (fp[r] * cfg.peak_hours + fo[r] * cfg.offpeak_hours) for r in 1:n) <= regular_budget)

    # Frequency bounds linked to route selection
    for r in 1:n
        @constraint(m, fp[r] >= cfg.bus_f_min_peak * x[r])
        @constraint(m, fp[r] <= cfg.bus_f_max_peak * x[r])
        @constraint(m, fo[r] >= cfg.bus_f_min_offpeak * x[r])
        @constraint(m, fo[r] <= cfg.bus_f_max_offpeak * x[r])
    end

    # Overlap constraints: at most one from each overlapping pair
    for (i, j) in overlapping_pairs
        @constraint(m, x[i] + x[j] <= 1)
    end

    optimize!(m)

    if termination_status(m) != OPTIMAL && termination_status(m) != LOCALLY_SOLVED
        @warn "Bootstrap optimization failed" status=termination_status(m)
        return
    end

    # Collect active routes
    active_routes = BusRoute[]
    total_cost = 0.0
    total_ridership = 0.0

    for r in 1:n
        if value(x[r]) > 0.5
            candidates[r].active = true
            fp_val = value(fp[r])
            fo_val = value(fo[r])
            candidates[r].peak_frequency = fp_val
            candidates[r].offpeak_frequency = fo_val
            candidates[r].frequency = fp_val * cfg.peak_hours + fo_val * cfg.offpeak_hours
            push!(active_routes, candidates[r])
            total_cost += costs[r] * candidates[r].frequency
            total_ridership += coverage[r]
        end
    end

    # Post-MILP diversity filter: MILP only enforces pairwise constraints.
    # A cluster of 3+ routes where no pair exceeds the threshold individually
    # can all be selected. Greedy post-filter catches these.
    sort!(active_routes, by=r -> -r.ridership)
    filtered = BusRoute[]
    for route in active_routes
        dominated = any(filtered) do existing
            _path_overlap(route, existing) > 0.5
        end
        if dominated
            route.active = false
            total_cost -= route.cost_per_trip * route.frequency
            total_ridership -= route.ridership
            @info "Post-MILP diversity: dropped overlapping route" name=route.name
        else
            push!(filtered, route)
        end
    end
    active_routes = filtered

    transit.routes = active_routes
    transit.total_cost = total_cost
    transit.total_ridership = total_ridership

    n_overlap = length(overlapping_pairs)
    @info "Bootstrap complete" routes=length(active_routes) candidates=n overlap_constraints=n_overlap total_cost=round(total_cost, digits=0)
end

# ══════════════════════════════════════════════════════════════════════════════
# Phase 2: Incremental evolution — per-stop memory and evaluation
# ══════════════════════════════════════════════════════════════════════════════

"""
    _evaluate_previous_modification!(transit)

Evaluate the modification made 2 cycles ago by comparing TOTAL SYSTEM
observed ridership (not just the modified route). Transit is a network —
adding a stop on one route can feed passengers to other routes via transfers,
or compete for the same riders. The system-wide metric captures both effects.

Waits 2 cycles (4 steps) after modification to let agent mode choices stabilize.
Reverts the modified route's stops if total system ridership dropped.
"""
function _evaluate_previous_modification!(transit::TransitSystem)
    idx = transit.last_modified_route_idx
    (idx <= 0 || idx > length(transit.routes)) && return

    # Wait 2 cycles after modification before evaluating
    cycles_since = transit.optimization_count - transit.last_modified_cycle
    cycles_since < 2 && return

    # Clear pending state
    transit.last_modified_route_idx = 0
    transit.last_modified_cycle = 0

    route = transit.routes[idx]
    isempty(route.prev_stops) && return

    # Compare TOTAL system ridership, not just this route
    current_system = sum(r.observed_ridership for r in transit.routes if r.active; init=0.0)
    prev_system = transit.prev_system_ridership

    # Allow 5% tolerance for stochastic noise
    if current_system < prev_system * 0.95 && prev_system > 0.0
        # Revert: system-wide ridership dropped
        route.stops = route.prev_stops
        route.path_nodes = route.prev_path_nodes
        @info "Reverted modification (system ridership dropped)" route=route.name system_now=round(current_system, digits=0) system_before=round(prev_system, digits=0)
    else
        @info "Kept modification (system ridership stable/improved)" route=route.name system_now=round(current_system, digits=0) system_before=round(prev_system, digits=0)
    end

    # Clear memory
    route.prev_stops = BusStop[]
    route.prev_path_nodes = Int[]
    route.prev_observed_ridership = 0.0
    transit.prev_system_ridership = 0.0
end

# ── Route modification: ONE small change to ONE route per cycle ──────────────

"""
    _modify_one_route!(model)

Scan ALL active routes for the best improvement opportunity, then apply
ONE small mutation. Evaluates potential mutations across all routes and
picks the one with the highest expected impact:

- Routes with gaps >800m → insert stops (high impact: new catchment areas)
- Routes with dead stops → remove (medium impact: simplify route)
- Routes with weak stops → move to better positions (medium impact)
- Routes with uncovered areas beyond terminal → extend (high impact)

Stores system-wide ridership before modification for later evaluation.
"""
function _modify_one_route!(model)
    cfg = model.config
    grid = model.zone_grid
    osm_graph = model.osm_graph_drive
    transit = model.transit

    # Skip if a previous modification is still pending evaluation
    transit.last_modified_route_idx > 0 && return

    # Score each route for each mutation type, pick the best opportunity
    # Scoring: how many people could be reached / how much improvement expected
    best_score = 0.0
    best_route_idx = 0
    best_mutation = :none  # :insert, :remove, :move, :extend

    for (ri, route) in enumerate(transit.routes)
        route.active || continue
        route.route_type == :corridor && continue  # corridors managed separately
        isempty(route.stops) && continue
        !isempty(route.prev_stops) && continue

        # Score insertions: sum population in gaps >800m that aren't covered
        for i in 1:(length(route.stops) - 1)
            d_m = haversine_km(route.stops[i].lat, route.stops[i].lon,
                               route.stops[i + 1].lat, route.stops[i + 1].lon) * 1000.0
            if d_m >= 800.0
                # Estimate population in the gap's midpoint area
                mid_lat = (route.stops[i].lat + route.stops[i + 1].lat) / 2
                mid_lon = (route.stops[i].lon + route.stops[i + 1].lon) / 2
                gc = latlon_to_grid(grid, mid_lat, mid_lon)
                if gc !== nothing
                    pop = _node_coverage_pop(0, mid_lat, mid_lon, grid)
                    # Score: population × gap_factor (larger gaps = more potential)
                    score = Float64(pop) * (d_m / 800.0)
                    if score > best_score
                        best_score = score
                        best_route_idx = ri
                        best_mutation = :insert
                    end
                end
            end
        end

        # Score dead stop removal: value = simplification, freeing passengers
        if length(route.stops) > 3
            for i in 2:(length(route.stops) - 1)
                s = route.stops[i]
                if s.daily_boardings + s.daily_alightings < 0.5
                    # Small positive score for removing clutter
                    score = 10.0
                    if score > best_score
                        best_score = score
                        best_route_idx = ri
                        best_mutation = :remove
                    end
                    break  # only score first dead stop
                end
            end
        end

        # Score stop moves: potential population gain from moving weak stops
        for i in 2:(length(route.stops) - 1)
            s = route.stops[i]
            s.daily_boardings + s.daily_alightings >= 1.0 && continue
            current_pop = _stop_coverage_pop(s, grid)
            # Estimate: how much better could this spot be?
            for nid in route.path_nodes
                !haskey(osm_graph.nodes, nid) && continue
                nd = osm_graph.nodes[nid]
                d_m = haversine_km(s.lat, s.lon, nd.location.lat, nd.location.lon) * 1000.0
                (d_m < 50.0 || d_m > 300.0) && continue
                pop = _node_coverage_pop(nid, nd.location.lat, nd.location.lon, grid)
                gain = Float64(pop - current_pop)
                if gain > best_score
                    best_score = gain
                    best_route_idx = ri
                    best_mutation = :move
                end
                break  # just check a few to save time
            end
        end
    end

    best_route_idx <= 0 && return

    route = transit.routes[best_route_idx]

    # ── Save current state + system ridership for later evaluation ────
    route.prev_stops = [BusStop(s.node_id, s.lat, s.lon, s.name,
                                s.daily_boardings, s.daily_alightings) for s in route.stops]
    route.prev_path_nodes = copy(route.path_nodes)
    route.prev_observed_ridership = route.observed_ridership
    transit.last_modified_route_idx = best_route_idx
    transit.last_modified_cycle = transit.optimization_count
    transit.prev_system_ridership = sum(r.observed_ridership for r in transit.routes if r.active; init=0.0)

    # Apply the chosen mutation
    mutated = false
    if best_mutation == :insert
        mutated = _try_insert_stops_in_gaps!(route, model)
    elseif best_mutation == :remove
        mutated = _try_remove_dead_stop!(route)
    elseif best_mutation == :move
        mutated = _try_move_weak_stops!(route, model)
    end

    # Fallback: try extension if primary mutation didn't work
    mutated || (mutated = _try_extend_route!(route, model))

    if !mutated
        route.prev_stops = BusStop[]
        route.prev_path_nodes = Int[]
        route.prev_observed_ridership = 0.0
        transit.last_modified_route_idx = 0
        transit.last_modified_cycle = 0
        transit.prev_system_ridership = 0.0
    else
        # Record modifications for animation overlay
        _record_stop_modifications!(transit, route, model.step_count)
    end
end

"""
    _record_stop_modifications!(transit, route, step)

Compare current route stops to prev_stops and record what changed
(added/moved/removed) for animation frame visualization.

Modifications fade after 6 steps (~3 years at 2 steps/year).
"""
function _record_stop_modifications!(transit::TransitSystem, route::BusRoute, step::Int)
    prev = route.prev_stops
    curr = route.stops
    rname = route.name

    # Expire old modifications (fade after 6 steps)
    filter!(m -> step - m.step < 6, transit.recent_modifications)

    prev_ids = Set(s.node_id for s in prev)
    curr_ids = Set(s.node_id for s in curr)

    # Removed stops: in prev but not in curr
    for s in prev
        if !(s.node_id in curr_ids)
            push!(transit.recent_modifications,
                StopModification(s.lat, s.lon, :removed, step, rname))
        end
    end

    # Added stops: in curr but not in prev
    for s in curr
        if !(s.node_id in prev_ids)
            push!(transit.recent_modifications,
                StopModification(s.lat, s.lon, :added, step, rname))
        end
    end

    # Moved stops: same count but different positions — find closest pairs
    # that changed position (node_id changed but geographic proximity matches)
    for ps in prev
        ps.node_id in curr_ids && continue  # still exists unchanged
        # Find the nearest new stop that wasn't in prev (= was added)
        best_d = Inf
        best_cs = nothing
        for cs in curr
            cs.node_id in prev_ids && continue
            d = haversine_km(ps.lat, ps.lon, cs.lat, cs.lon) * 1000.0
            if d < best_d && d < 500.0  # within 500m = likely a move, not add+remove
                best_d = d
                best_cs = cs
            end
        end
        if best_cs !== nothing
            # Reclassify: remove the :added and :removed, add :moved_from + :moved_to
            filter!(m -> !(m.step == step && m.lat == ps.lat && m.lon == ps.lon && m.mod_type == :removed), transit.recent_modifications)
            filter!(m -> !(m.step == step && m.lat == best_cs.lat && m.lon == best_cs.lon && m.mod_type == :added), transit.recent_modifications)
            push!(transit.recent_modifications,
                StopModification(ps.lat, ps.lon, :moved_from, step, rname))
            push!(transit.recent_modifications,
                StopModification(best_cs.lat, best_cs.lon, :moved_to, step, rname))
        end
    end
end

"""Remove ONE zero-ridership interior stop. Keep ≥3 stops, never touch terminals."""
function _try_remove_dead_stop!(route::BusRoute)
    length(route.stops) <= 3 && return false
    for i in 2:(length(route.stops) - 1)
        s = route.stops[i]
        if s.daily_boardings + s.daily_alightings < 0.5
            @info "Modified route: removed dead stop" route=route.name stop=s.name
            deleteat!(route.stops, i)
            return true
        end
    end
    return false
end

"""Move 1-2 low-ridership interior stops to nearby higher-population path nodes."""
function _try_move_weak_stops!(route::BusRoute, model)
    osm_graph = model.osm_graph_drive
    grid = model.zone_grid
    moves = 0
    for i in 2:(length(route.stops) - 1)
        moves >= 2 && break
        s = route.stops[i]
        s.daily_boardings + s.daily_alightings >= 1.0 && continue

        best_pop = _stop_coverage_pop(s, grid)
        best_node = s.node_id
        best_lat = s.lat
        best_lon = s.lon

        for nid in route.path_nodes
            !haskey(osm_graph.nodes, nid) && continue
            nd = osm_graph.nodes[nid]
            d_m = haversine_km(s.lat, s.lon, nd.location.lat, nd.location.lon) * 1000.0
            (d_m < 50.0 || d_m > 300.0) && continue
            # Spacing check against other stops
            too_close = any(
                j != i && haversine_km(nd.location.lat, nd.location.lon,
                    route.stops[j].lat, route.stops[j].lon) * 1000.0 < 200.0
                for j in eachindex(route.stops))
            too_close && continue
            pop = _node_coverage_pop(nid, nd.location.lat, nd.location.lon, grid)
            if pop > best_pop * 1.3  # require 30% improvement
                best_pop = pop
                best_node = nid
                best_lat = nd.location.lat
                best_lon = nd.location.lon
            end
        end

        if best_node != s.node_id
            old_name = s.name
            cfg_ns = model.config
            route.stops[i] = BusStop(best_node, best_lat, best_lon,
                name_stop(best_lat, best_lon, model.map_features, old_name;
                          center_lat=cfg_ns.center_lat, center_lon=cfg_ns.center_lon))
            moves += 1
            @info "Modified route: moved stop" route=route.name old=old_name new=route.stops[i].name
        end
    end
    return moves > 0
end

"""Insert 1-2 stops in gaps >800m between consecutive stops."""
function _try_insert_stops_in_gaps!(route::BusRoute, model)
    length(route.stops) < 2 && return false
    osm_graph = model.osm_graph_drive
    grid = model.zone_grid
    inserts = 0
    i = 1
    while i < length(route.stops) && inserts < 2
        d_m = haversine_km(route.stops[i].lat, route.stops[i].lon,
                           route.stops[i + 1].lat, route.stops[i + 1].lon) * 1000.0
        if d_m >= 800.0
            best_pop = 0
            best_node = 0
            best_lat = 0.0
            best_lon = 0.0
            nid_a = route.stops[i].node_id
            nid_b = route.stops[i + 1].node_id
            in_seg = false
            for nid in route.path_nodes
                nid == nid_a && (in_seg = true)
                nid == nid_b && break
                !in_seg && continue
                nid == nid_a && continue
                !haskey(osm_graph.nodes, nid) && continue
                nd = osm_graph.nodes[nid]
                d_prev = haversine_km(nd.location.lat, nd.location.lon,
                                      route.stops[i].lat, route.stops[i].lon) * 1000.0
                d_next = haversine_km(nd.location.lat, nd.location.lon,
                                      route.stops[i + 1].lat, route.stops[i + 1].lon) * 1000.0
                (d_prev < 300.0 || d_next < 300.0) && continue
                pop = _node_coverage_pop(nid, nd.location.lat, nd.location.lon, grid)
                if pop > best_pop && pop >= 20
                    best_pop = pop
                    best_node = nid
                    best_lat = nd.location.lat
                    best_lon = nd.location.lon
                end
            end
            if best_node > 0
                cfg_ns = model.config
                new_stop = BusStop(best_node, best_lat, best_lon,
                    name_stop(best_lat, best_lon, model.map_features, "";
                              center_lat=cfg_ns.center_lat, center_lon=cfg_ns.center_lon))
                insert!(route.stops, i + 1, new_stop)
                inserts += 1
                @info "Modified route: inserted stop" route=route.name stop=new_stop.name
                i += 1  # skip past new stop
            end
        end
        i += 1
    end
    return inserts > 0
end

"""Extend route by 1-2 stops beyond terminal into uncovered populated areas."""
function _try_extend_route!(route::BusRoute, model)
    length(route.stops) < 2 && return false
    cfg = model.config
    osm_graph = model.osm_graph_drive
    grid = model.zone_grid

    terminal = route.stops[end]
    gc_term = latlon_to_grid(grid, terminal.lat, terminal.lon)
    gc_term === nothing && return false

    best_target_pop = 0
    best_target_node = 0
    sheds_all = model.walking_sheds
    radius_cells = round(Int, 1000.0 / grid.cell_size_m)
    r0, c0 = gc_term

    for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
        nr, nc = r0 + dr, c0 + dc
        (1 <= nr <= grid.rows && 1 <= nc <= grid.cols) || continue
        p = grid.parcels[nr, nc]
        p.population < 20 && continue
        d_m = haversine_km(terminal.lat, terminal.lon, p.center_lat, p.center_lon) * 1000.0
        (d_m < 500.0 || d_m > 1000.0) && continue
        # Check if already covered by any walking shed
        covered = any(haskey(cells, (nr, nc)) for (_, cells) in sheds_all)
        covered && continue
        if p.population > best_target_pop && p.nearest_node > 0
            best_target_pop = p.population
            best_target_node = p.nearest_node
        end
    end

    (best_target_node <= 0 || best_target_node == terminal.node_id) && return false

    bus_w = model.bus_weights
    ext_path = shortest_path_nodes(osm_graph, terminal.node_id, best_target_node; weights=bus_w)
    (isempty(ext_path) || length(ext_path) < 2) && return false

    # Append extension to path_nodes
    if !isempty(route.path_nodes) && route.path_nodes[end] == ext_path[1]
        append!(route.path_nodes, ext_path[2:end])
    else
        append!(route.path_nodes, ext_path)
    end
    route.path_nodes = validate_path_continuity(route.path_nodes, osm_graph)

    # Place 1-2 stops on extension
    extended = false
    ext_stops = place_stops_on_path(ext_path, osm_graph, grid, model, cfg)
    for es in ext_stops
        too_close = any(
            haversine_km(es.lat, es.lon, s.lat, s.lon) * 1000.0 < 300.0
            for s in route.stops)
        if !too_close
            named = BusStop(es.node_id, es.lat, es.lon,
                name_stop(es.lat, es.lon, model.map_features, es.name;
                          center_lat=cfg.center_lat, center_lon=cfg.center_lon))
            push!(route.stops, named)
            extended = true
            @info "Modified route: extended with stop" route=route.name stop=named.name
        end
    end

    if extended
        route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km
    end
    return extended
end

# ── New route addition ───────────────────────────────────────────────────────

"""
    _try_add_new_route!(model)

Try to add ONE new route. Generates candidates, filters to those whose
population catchment overlaps <50% with existing routes, picks the best
by estimated ridership. Only adds if budget allows minimum frequency.

Catchment overlap: for each candidate stop, compute population within 500m.
If >50% of that population is also within 500m of an existing route's stop,
the candidate cannibalizes existing passengers and is rejected.
"""
function _try_add_new_route!(model)
    cfg = model.config
    transit = model.transit
    grid = model.zone_grid

    # Generate candidates
    loop_candidates = generate_candidate_routes(model)
    feeder_candidates = generate_feeder_routes(model)
    radial_candidates = generate_radial_routes(model)
    candidates = vcat(loop_candidates, feeder_candidates, radial_candidates)
    isempty(candidates) && return

    # Merge nearby stops for consistent comparison
    all_for_merge = vcat(transit.routes, candidates)
    _merge_nearby_stops!(all_for_merge, model.map_features)

    # Build set of grid cells covered by existing routes' stops (within 500m)
    existing_covered = Set{Tuple{Int, Int}}()
    for route in transit.routes
        route.active || continue
        for s in route.stops
            gc = latlon_to_grid(grid, s.lat, s.lon)
            gc === nothing && continue
            r0, c0 = gc
            radius_cells = round(Int, 500.0 / grid.cell_size_m)
            for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
                nr, nc = r0 + dr, c0 + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                    d_m = haversine_km(s.lat, s.lon,
                        grid.parcels[nr, nc].center_lat, grid.parcels[nr, nc].center_lon) * 1000.0
                    d_m <= 500.0 && push!(existing_covered, (nr, nc))
                end
            end
        end
    end

    # Filter candidates by population catchment overlap
    viable = BusRoute[]
    for c in candidates
        total_pop = 0
        overlapping_pop = 0
        for s in c.stops
            gc = latlon_to_grid(grid, s.lat, s.lon)
            gc === nothing && continue
            r0, c0 = gc
            radius_cells = round(Int, 500.0 / grid.cell_size_m)
            for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
                nr, nc = r0 + dr, c0 + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                    p = grid.parcels[nr, nc]
                    d_m = haversine_km(s.lat, s.lon, p.center_lat, p.center_lon) * 1000.0
                    if d_m <= 500.0 && p.population > 0
                        total_pop += p.population
                        if (nr, nc) in existing_covered
                            overlapping_pop += p.population
                        end
                    end
                end
            end
        end
        # Accept if <50% of catchment population is already served
        # AND path doesn't duplicate an existing route's road segments
        overlap_frac = total_pop > 0 ? overlapping_pop / total_pop : 1.0
        path_dominated = any(transit.routes) do existing
            existing.active || return false
            _path_overlap(c, existing) > cfg.max_path_overlap
        end
        if overlap_frac < 0.5 && !path_dominated
            push!(viable, c)
        end
    end

    isempty(viable) && return

    # Pick highest ridership estimate
    sort!(viable, by=r -> -r.ridership)
    best = viable[1]

    # Budget check: can we afford minimum frequency?
    # Use regular budget (total minus corridor reservation)
    regular_budget = cfg.bus_budget * (1.0 - cfg.corridor_budget_fraction)
    current_cost = sum(
        r.cost_per_trip * (r.peak_frequency * cfg.peak_hours + r.offpeak_frequency * cfg.offpeak_hours)
        for r in transit.routes if r.active && r.route_type != :corridor; init=0.0)
    min_new_cost = best.cost_per_trip * (cfg.bus_f_min_peak * cfg.peak_hours + cfg.bus_f_min_offpeak * cfg.offpeak_hours)

    if current_cost + min_new_cost > regular_budget
        return
    end

    best.active = true
    best.peak_frequency = cfg.bus_f_min_peak
    best.offpeak_frequency = cfg.bus_f_min_offpeak
    best.frequency = cfg.bus_f_min_peak * cfg.peak_hours + cfg.bus_f_min_offpeak * cfg.offpeak_hours
    push!(transit.routes, best)

    @info "Added new route" name=best.name type=best.route_type stops=length(best.stops) ridership_est=round(best.ridership, digits=0)
end

# ── Dead route removal ───────────────────────────────────────────────────────

"""
    _remove_dead_routes!(transit)

Deactivate routes with zero observed ridership. Waits until cycle 4+
to give new routes time to attract passengers.
"""
function _remove_dead_routes!(transit::TransitSystem)
    transit.optimization_count < 4 && return

    for route in transit.routes
        route.active || continue
        route.route_type == :corridor && continue  # corridors have their own lifecycle
        !isempty(route.prev_stops) && continue  # pending evaluation
        if route.observed_ridership < 0.5
            route.active = false
            @info "Deactivated dead route" name=route.name
        end
    end

    # Clean up inactive routes
    filter!(r -> r.active, transit.routes)
end

# ── Short route merging (szprycha / spoke) ───────────────────────────────────

"""
    _merge_short_routes!(model)

Merge active routes with ≤3 stops into longer routes. Short routes are
"spokes" that can be absorbed by a hub route sharing stops or with a
nearby terminal.

For each short route, find the best longer route to absorb it:
1. Shares ≥1 stop, OR has a terminal within 500m
2. Prefer most shared stops, then closest terminal proximity
3. Extend target route (prepend/append the short route's unique stops)
4. Recalculate cost_per_trip on the extended route
5. Deactivate the short route

Guard: maintain ≥2 active routes for network diversity.
"""
function _merge_short_routes!(model)
    transit = model.transit
    osm_graph = model.osm_graph_drive
    cfg = model.config

    n_active = count(r -> r.active, transit.routes)
    n_active < 3 && return  # need ≥2 after merge → only merge if ≥3 active

    merged_any = false
    for short_route in transit.routes
        short_route.active || continue
        short_route.route_type == :corridor && continue  # corridors managed separately
        length(short_route.stops) > 3 && continue
        !isempty(short_route.prev_stops) && continue  # pending evaluation, don't touch

        # Guard: maintain ≥2 active routes
        n_active = count(r -> r.active, transit.routes)
        n_active < 3 && break

        short_nodes = Set(s.node_id for s in short_route.stops)

        # Find best target route to absorb this short route
        best_target = nothing
        best_shared = 0
        best_proximity = Inf

        for target in transit.routes
            target.active || continue
            target === short_route && continue
            length(target.stops) <= 3 && continue  # don't merge two short routes

            # Count shared stops
            target_nodes = Set(s.node_id for s in target.stops)
            shared = length(short_nodes ∩ target_nodes)

            # Check terminal proximity (if no shared stops)
            proximity = Inf
            if shared == 0
                for t_term in (target.stops[1], target.stops[end])
                    for s_term in (short_route.stops[1], short_route.stops[end])
                        d = haversine_km(t_term.lat, t_term.lon, s_term.lat, s_term.lon)
                        d < proximity && (proximity = d)
                    end
                end
            end

            # Must share stops or have terminal within 500m
            (shared == 0 && proximity > 0.5) && continue

            # Prefer most shared, then closest proximity
            if shared > best_shared || (shared == best_shared && proximity < best_proximity)
                best_target = target
                best_shared = shared
                best_proximity = proximity
            end
        end

        best_target === nothing && continue

        # Determine which stops from short_route are new to target
        target_node_set = Set(s.node_id for s in best_target.stops)
        new_stops = [s for s in short_route.stops if !(s.node_id in target_node_set)]
        isempty(new_stops) && (short_route.active = false; merged_any = true; continue)

        # Decide prepend vs append by checking all four endpoint combinations.
        # The join point is where new_stops and target connect, so measure:
        #   prepend: new_stops[end] → target[1]  (last new stop next to target front)
        #   append:  target[end] → new_stops[1]   (first new stop next to target back)
        d_prepend = haversine_km(new_stops[end].lat, new_stops[end].lon,
                                  best_target.stops[1].lat, best_target.stops[1].lon)
        d_append = haversine_km(new_stops[1].lat, new_stops[1].lon,
                                 best_target.stops[end].lat, best_target.stops[end].lon)

        bus_w = model.bus_weights
        if d_prepend < d_append
            # Prepend: new_stops travel order preserved, last new stop connects to target front
            link = shortest_path_nodes(osm_graph, new_stops[end].node_id,
                                       best_target.stops[1].node_id; weights=bus_w)
            if !isempty(link) && length(link) >= 2
                best_target.stops = vcat(new_stops, best_target.stops)
                if !isempty(best_target.path_nodes) && link[end] == best_target.path_nodes[1]
                    best_target.path_nodes = vcat(link[1:end-1], best_target.path_nodes)
                else
                    best_target.path_nodes = vcat(link, best_target.path_nodes)
                end
                best_target.path_nodes = validate_path_continuity(best_target.path_nodes, osm_graph)
            else
                continue  # can't find connecting path
            end
        else
            # Append: target back → first new stop, new_stops travel order preserved
            link = shortest_path_nodes(osm_graph, best_target.stops[end].node_id,
                                       new_stops[1].node_id; weights=bus_w)
            if !isempty(link) && length(link) >= 2
                append!(best_target.stops, new_stops)
                if !isempty(best_target.path_nodes) && best_target.path_nodes[end] == link[1]
                    append!(best_target.path_nodes, link[2:end])
                else
                    append!(best_target.path_nodes, link)
                end
                best_target.path_nodes = validate_path_continuity(best_target.path_nodes, osm_graph)
            else
                continue  # can't find connecting path
            end
        end

        # Recalculate cost_per_trip for extended target
        best_target.cost_per_trip = route_distance_km(best_target, osm_graph) * cfg.bus_cost_per_trip_km
        short_route.active = false
        merged_any = true
        @info "Merged short route" short=short_route.name target=best_target.name new_stops=length(new_stops) total_stops=length(best_target.stops)
    end

    # Clean up deactivated routes
    if merged_any
        filter!(r -> r.active, transit.routes)
    end
end

# ── Frequency optimization (MILP, route selection fixed) ─────────────────────

"""
    _optimize_frequencies!(model)

Linear program: all active routes stay active, only peak/offpeak frequencies
are optimized to maximize demand-weighted coverage within budget.
"""
function _optimize_frequencies!(model)
    cfg = model.config
    transit = model.transit
    # Exclude corridor routes — they have their own budget and fixed frequency
    routes = filter(r -> r.active && r.route_type != :corridor, transit.routes)
    isempty(routes) && return

    # Budget for regular routes: total minus corridor reservation
    regular_budget = cfg.bus_budget * (1.0 - cfg.corridor_budget_fraction)

    n = length(routes)
    coverage = Float64[r.ridership for r in routes]
    costs = Float64[r.cost_per_trip for r in routes]

    # Feeder bonus
    if !isempty(cfg.external_cities)
        train_jobs = sum(c.jobs for c in cfg.external_cities if c.train_time_min !== nothing; init=0)
        bonus = 1.0 + train_jobs / 100_000
        for r in 1:n
            routes[r].route_type == :feeder && (coverage[r] *= bonus)
        end
    end

    # Blend coverage with observed ridership (trust observed data more over time)
    if transit.optimization_count > 1
        alpha = max(cfg.ridership_blend_alpha_min,
                    1.0 - cfg.ridership_blend_decay * (transit.optimization_count - 1))
        for r in 1:n
            obs = routes[r].observed_ridership
            obs > 0.0 && (coverage[r] = alpha * coverage[r] + (1 - alpha) * obs)
        end
    end

    # Demand weights: higher-ridership routes get more peak frequency
    demand_weights = ones(n)
    max_obs = maximum(r.observed_ridership for r in routes; init=1.0)
    if max_obs > 0.0
        for r in 1:n
            obs = routes[r].observed_ridership
            obs > 0.0 && (demand_weights[r] = 0.5 + obs / max_obs)
        end
    end

    m = Model(HiGHS.Optimizer)
    set_silent(m)

    @variable(m, fp[1:n] >= 0)
    @variable(m, fo[1:n] >= 0)

    @objective(m, Max,
        sum(coverage[r] * (fp[r] + fo[r]) for r in 1:n) +
        cfg.demand_freq_weight * sum(demand_weights[r] * fp[r] for r in 1:n)
    )

    @constraint(m, sum(costs[r] * (fp[r] * cfg.peak_hours + fo[r] * cfg.offpeak_hours) for r in 1:n) <= regular_budget)

    for r in 1:n
        @constraint(m, fp[r] >= cfg.bus_f_min_peak)
        @constraint(m, fp[r] <= cfg.bus_f_max_peak)
        @constraint(m, fo[r] >= cfg.bus_f_min_offpeak)
        @constraint(m, fo[r] <= cfg.bus_f_max_offpeak)
    end

    optimize!(m)

    if termination_status(m) != OPTIMAL && termination_status(m) != LOCALLY_SOLVED
        @warn "Frequency optimization failed" status=termination_status(m)
        return
    end

    total_cost = 0.0
    total_ridership = 0.0
    for r in 1:n
        fp_val = value(fp[r])
        fo_val = value(fo[r])
        routes[r].peak_frequency = fp_val
        routes[r].offpeak_frequency = fo_val
        routes[r].frequency = fp_val * cfg.peak_hours + fo_val * cfg.offpeak_hours
        total_cost += costs[r] * routes[r].frequency
        total_ridership += coverage[r] * min(1.0, fp_val / 3.0)
    end

    transit.total_cost = total_cost
    transit.total_ridership = total_ridership
end

# ══════════════════════════════════════════════════════════════════════════════
# Helper functions
# ══════════════════════════════════════════════════════════════════════════════

"""Population within 500m of a stop (for mutation scoring)."""
function _stop_coverage_pop(stop::BusStop, grid::ZoneGrid)
    return _node_coverage_pop(stop.node_id, stop.lat, stop.lon, grid)
end

"""Population within 500m of a lat/lon position."""
function _node_coverage_pop(node_id::Int, lat::Float64, lon::Float64, grid::ZoneGrid)
    gc = latlon_to_grid(grid, lat, lon)
    gc === nothing && return 0
    r0, c0 = gc
    radius_cells = round(Int, 500.0 / grid.cell_size_m)
    pop = 0
    for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
        nr, nc = r0 + dr, c0 + dc
        if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
            p = grid.parcels[nr, nc]
            d_m = haversine_km(lat, lon, p.center_lat, p.center_lon) * 1000.0
            d_m <= 500.0 && (pop += p.population)
        end
    end
    return pop
end

# ── Route similarity ─────────────────────────────────────────────────────────

"""
    _route_jaccard(a::BusRoute, b::BusRoute) -> Float64

Jaccard similarity of two routes based on stop node_ids.
Also counts stops within 200m as matching (handles stop merging).
"""
function _route_jaccard(a::BusRoute, b::BusRoute)
    (isempty(a.stops) || isempty(b.stops)) && return 0.0

    a_nodes = Set(s.node_id for s in a.stops)
    b_nodes = Set(s.node_id for s in b.stops)

    intersection = length(a_nodes ∩ b_nodes)

    # Fuzzy matches: stops within 200m that aren't exact matches
    for sa in a.stops
        sa.node_id in b_nodes && continue
        for sb in b.stops
            sb.node_id in a_nodes && continue
            if haversine_km(sa.lat, sa.lon, sb.lat, sb.lon) * 1000.0 < 200.0
                intersection += 1
                break
            end
        end
    end

    # Use unique node counts (from Sets), not raw stop counts which include
    # duplicates from path bouncing — raw length deflates the denominator.
    union_size = length(a_nodes) + length(b_nodes) - intersection
    return union_size > 0 ? intersection / union_size : 0.0
end

"""
    _path_overlap(a::BusRoute, b::BusRoute) -> Float64

Szymkiewicz-Simpson coefficient on undirected path edges.

Measures containment: what fraction of the *smaller* route's path is shared
with the larger route. A 5-stop feeder sharing 80% of its path with a
20-stop loop has Jaccard ~0.2 but Simpson = 0.8 — correctly flagging
the feeder as mostly redundant. For small towns where routes are short,
containment is the right question to ask.
"""
function _path_overlap(a::BusRoute, b::BusRoute)
    (length(a.path_nodes) < 2 || length(b.path_nodes) < 2) && return 0.0
    edges_a = Set(minmax(a.path_nodes[i], a.path_nodes[i+1]) for i in 1:length(a.path_nodes)-1)
    edges_b = Set(minmax(b.path_nodes[i], b.path_nodes[i+1]) for i in 1:length(b.path_nodes)-1)
    isect = length(edges_a ∩ edges_b)
    smaller = min(length(edges_a), length(edges_b))
    return smaller > 0 ? isect / smaller : 0.0
end

# ── Stop merging ─────────────────────────────────────────────────────────────

const STOP_MERGE_DIST_M = 200.0
const STOP_MERGE_NEAR_STATION_M = 300.0

"""
    _merge_nearby_stops!(candidates, map_features)

Merge bus stops within 200m across routes (300m near train stations).
First-seen stop becomes canonical; later stops snap to it.
"""
function _merge_nearby_stops!(candidates::Vector{BusRoute}, map_features::MapFeatures)
    station_coords = Tuple{Float64, Float64}[]
    for pf in map_features.points
        pf.feature_type == :train_station || continue
        push!(station_coords, (pf.lat, pf.lon))
    end

    function near_station(lat, lon)
        for (slat, slon) in station_coords
            haversine_km(lat, lon, slat, slon) * 1000.0 < STOP_MERGE_NEAR_STATION_M && return true
        end
        return false
    end

    canonical = BusStop[]
    n_merged = 0

    # Seed canonical with train station stops first
    for route in candidates
        for stop in route.stops
            if near_station(stop.lat, stop.lon)
                already = any(haversine_km(stop.lat, stop.lon, cs.lat, cs.lon) * 1000.0 < STOP_MERGE_NEAR_STATION_M for cs in canonical)
                if !already
                    push!(canonical, BusStop(stop.node_id, stop.lat, stop.lon, stop.name))
                end
            end
        end
    end

    # Merge all stops
    for route in candidates
        for (si, stop) in enumerate(route.stops)
            merge_r = near_station(stop.lat, stop.lon) ? STOP_MERGE_NEAR_STATION_M : STOP_MERGE_DIST_M
            merged = false
            for cs in canonical
                if haversine_km(stop.lat, stop.lon, cs.lat, cs.lon) * 1000.0 < merge_r
                    stop.node_id = cs.node_id
                    stop.lat = cs.lat
                    stop.lon = cs.lon
                    if startswith(stop.name, "R-S") || startswith(stop.name, "F-S")
                        stop.name = cs.name
                    end
                    route.stops[si] = stop
                    merged = true
                    n_merged += 1
                    break
                end
            end
            !merged && push!(canonical, stop)
        end
    end

    # Remove duplicate consecutive stops within each route
    for route in candidates
        isempty(route.stops) && continue
        unique_stops = BusStop[route.stops[1]]
        for i in 2:length(route.stops)
            route.stops[i].node_id != unique_stops[end].node_id && push!(unique_stops, route.stops[i])
        end
        route.stops = unique_stops
    end

    n_merged > 0 && @info "Merged nearby stops" merged=n_merged canonical=length(canonical)
end

# ── Transit score update ─────────────────────────────────────────────────────

"""
    update_transit_scores!(model)

Update transit_score per grid cell from walking shed reachability
and route frequency. Distance-decayed: exp(-walk_dist / 0.3).
"""
function update_transit_scores!(model)
    grid = model.zone_grid
    transit = model.transit
    sheds = model.walking_sheds

    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].transit_score = 0.0
    end

    use_sheds = !isempty(sheds)

    for route in transit.routes
        route.active || continue
        freq_weight = route.frequency / model.config.bus_f_max

        for stop in route.stops
            if use_sheds && haskey(sheds, stop.node_id)
                for ((r, c), walk_dist) in sheds[stop.node_id]
                    weight = exp(-walk_dist / 0.3)
                    grid.parcels[r, c].transit_score = min(1.0,
                        grid.parcels[r, c].transit_score + freq_weight * weight)
                end
            else
                gc = latlon_to_grid(grid, stop.lat, stop.lon)
                gc === nothing && continue
                sr, sc = gc
                for dr in -10:10, dc in -10:10
                    nr, nc = sr + dr, sc + dc
                    if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                        cell_d_km = haversine_km(
                            grid.parcels[nr, nc].center_lat, grid.parcels[nr, nc].center_lon,
                            stop.lat, stop.lon)
                        score_contrib = freq_weight * exp(-cell_d_km / 0.3)
                        grid.parcels[nr, nc].transit_score = min(1.0,
                            grid.parcels[nr, nc].transit_score + score_contrib)
                    end
                end
            end
        end
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# Growth corridor routes (Phase 19)
#
# Policy-driven routes connecting growing villages to town center / train
# stations. Reserved budget (corridor_budget_fraction of total) ensures
# villages get service even when city-center routes are more cost-efficient.
# Corridors are protected from dead route removal and frequency squeezing.
# ══════════════════════════════════════════════════════════════════════════════

"""
    _update_corridor_routes!(model)

Manage growth corridor routes — policy-driven bus lines to growing villages.

Three phases each optimization cycle:
1. **Graduate**: If a corridor route has high ridership (> graduation threshold),
   convert it to a regular route. This frees a corridor slot.
2. **Slow removal**: If a corridor's village stopped growing AND ridership is
   very low (< 5 daily after 20+ steps), deactivate it to free the slot.
3. **Create**: If a corridor slot is open, scan for "emerging settlements"
   outside transit coverage and connect the best one.

Budget: uses `corridor_budget_fraction` of total bus_budget, separate from
the regular MILP optimization.
"""
function _update_corridor_routes!(model)
    cfg = model.config
    transit = model.transit
    grid = model.zone_grid

    # Total corridor budget
    corridor_budget = cfg.bus_budget * cfg.corridor_budget_fraction

    # Current corridor routes
    corridors = [r for r in transit.routes if r.active && r.route_type == :corridor]

    # ── Phase 1: Graduate successful corridors to regular routes ──────────
    for route in corridors
        if route.observed_ridership >= cfg.corridor_graduation_ridership
            route.route_type = :loop  # graduate to regular route type
            @info "Corridor graduated to regular route" name=route.name ridership=round(route.observed_ridership, digits=0)
        end
    end

    # Refresh list after graduations
    corridors = [r for r in transit.routes if r.active && r.route_type == :corridor]

    # ── Phase 2: Slow removal of failed corridors ────────────────────────
    # Only after 20+ optimization cycles AND very low ridership AND no growth.
    # Corridors are a public service commitment — removal is very conservative.
    for route in corridors
        # Only consider removal after many optimization cycles have passed
        transit.optimization_count < 20 && continue
        route.observed_ridership >= 5.0 && continue

        # Check if target area is still growing (aggregate neighborhood, not single cell)
        target = _corridor_target_cell(route, grid)
        if target !== nothing
            pop_hist = model.population_history
            # Sum population history across target cell and its immediate neighbors
            # to avoid single-cell noise and capture village-scale trends
            tr, tc = target
            agg_hist = Float64[]
            for dr in -2:2, dc in -2:2
                nr, nc = tr + dr, tc + dc
                1 <= nr <= grid.rows && 1 <= nc <= grid.cols || continue
                key = (nr, nc)
                haskey(pop_hist, key) || continue
                h = pop_hist[key]
                if isempty(agg_hist)
                    agg_hist = Float64.(h)
                elseif length(h) == length(agg_hist)
                    agg_hist .+= h
                end
            end
            if length(agg_hist) >= 2
                # Compare average of recent half vs older half (robust to buffer trimming)
                mid = div(length(agg_hist), 2)
                old_avg = sum(agg_hist[1:mid]) / mid
                recent_avg = sum(agg_hist[mid+1:end]) / (length(agg_hist) - mid)
                recent_avg > old_avg && continue
            end
        end

        route.active = false
        @info "Deactivated stagnant corridor" name=route.name cycle=transit.optimization_count ridership=round(route.observed_ridership, digits=1)
    end

    # Clean up and refresh
    filter!(r -> r.active || r.route_type != :corridor, transit.routes)
    corridors = [r for r in transit.routes if r.active && r.route_type == :corridor]

    # ── Phase 3: Create new corridor if slot is available ────────────────
    n_corridors = length(corridors)
    n_corridors >= cfg.max_corridor_routes && return

    # Budget available for new corridor (corridor budget minus existing corridor costs)
    used_budget = sum(
        r.cost_per_trip * (r.peak_frequency * cfg.peak_hours + r.offpeak_frequency * cfg.offpeak_hours)
        for r in corridors; init=0.0)
    available = corridor_budget - used_budget
    available <= 0.0 && return

    # Scan for emerging settlements outside transit coverage
    candidates = _find_corridor_candidates(model)
    isempty(candidates) && return

    # Pick the best candidate and create a route
    best = candidates[1]  # sorted by score, best first
    village_cell, village_pop, village_growth, village_lat, village_lon = best

    # Find nearest transit hub: train station preferred, else highest-boarding stop
    hub = _find_nearest_hub(model, village_lat, village_lon)
    hub === nothing && return

    hub_node, hub_lat, hub_lon, hub_name = hub

    # Build route from hub to village
    osm_graph = model.osm_graph_drive
    bus_w = model.bus_weights

    # Find village node
    village_node = grid.parcels[village_cell...].nearest_node
    village_node == 0 && return

    # Route path: hub → village
    path_nodes = shortest_path_nodes(osm_graph, hub_node, village_node; weights=bus_w)
    isempty(path_nodes) && return
    path_nodes = validate_path_continuity(path_nodes, osm_graph)
    isempty(path_nodes) && return

    # Place stops along path
    stops = place_stops_on_path(path_nodes, osm_graph, grid, model, cfg)
    length(stops) < 2 && return

    # Enrich stop names
    features = model.map_features
    stops = [BusStop(s.node_id, s.lat, s.lon,
                     name_stop(s.lat, s.lon, features, s.name;
                               center_lat=cfg.center_lat, center_lon=cfg.center_lon))
             for s in stops]

    # Determine village name for route label
    village_name = _nearest_place_name(village_lat, village_lon, features)
    if isempty(village_name)
        village_name = stops[end].name
    end
    route_name = "C: $hub_name → $village_name"

    # Compute route cost — check if it fits in corridor budget
    transit.next_corridor_id += 1
    route = BusRoute(
        3000 + transit.next_corridor_id,  # ID range: 3000+, monotonic to avoid collisions
        route_name,
        stops, path_nodes,
        cfg.bus_f_min,
        0.0, 0.0, true,
        :corridor,
        cfg.bus_f_min_peak,
        cfg.bus_f_min_offpeak,
        0.0  # observed_ridership
    )
    route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km

    min_cost = route.cost_per_trip * (cfg.bus_f_min_peak * cfg.peak_hours + cfg.bus_f_min_offpeak * cfg.offpeak_hours)
    if min_cost > available
        @info "Corridor route too expensive for remaining budget" name=route_name cost=round(min_cost, digits=0) available=round(available, digits=0)
        return
    end

    route.ridership = Float64(_estimate_route_ridership(stops, grid))
    push!(transit.routes, route)

    @info "Created growth corridor route" name=route_name village=village_name population=village_pop growth=round(village_growth, digits=2) stops=length(stops) cost=round(min_cost, digits=0)
end

"""
    _find_corridor_candidates(model) -> Vector{Tuple}

Find settlement clusters outside transit coverage that are growing.

Returns sorted list of (cell, population, growth_rate, lat, lon) tuples,
best candidates first. Score = population × growth_rate × distance_to_hub.
"""
function _find_corridor_candidates(model)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    pop_hist = model.population_history

    cover_radius = cfg.corridor_coverage_radius_m

    # Build set of cells covered by existing transit stops
    covered = Set{Tuple{Int,Int}}()
    for route in transit.routes
        route.active || continue
        for s in route.stops
            gc = latlon_to_grid(grid, s.lat, s.lon)
            gc === nothing && continue
            r0, c0 = gc
            radius_cells = round(Int, cover_radius / grid.cell_size_m)
            for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
                nr, nc = r0 + dr, c0 + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                    d_m = haversine_km(s.lat, s.lon,
                        grid.parcels[nr, nc].center_lat, grid.parcels[nr, nc].center_lon) * 1000.0
                    d_m <= cover_radius && push!(covered, (nr, nc))
                end
            end
        end
    end

    # Find uncovered cells with population and growth
    # Aggregate nearby cells into clusters (5-cell radius ≈ 250m)
    cluster_radius = 5
    visited = Set{Tuple{Int,Int}}()
    candidates = Tuple{Tuple{Int,Int}, Int, Float64, Float64, Float64}[]

    for r in 1:grid.rows, c in 1:grid.cols
        (r, c) in covered && continue
        (r, c) in visited && continue
        p = grid.parcels[r, c]
        p.population < 10 && continue  # skip very sparse cells

        # Cluster: sum population in nearby uncovered cells
        cluster_pop = 0
        cluster_lat = 0.0
        cluster_lon = 0.0
        cluster_count = 0
        cluster_cells = Tuple{Int,Int}[]
        for dr in -cluster_radius:cluster_radius, dc in -cluster_radius:cluster_radius
            nr, nc = r + dr, c + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                (nr, nc) in covered && continue
                cp = grid.parcels[nr, nc]
                if cp.population > 0
                    cluster_pop += cp.population
                    cluster_lat += cp.center_lat
                    cluster_lon += cp.center_lon
                    cluster_count += 1
                    push!(cluster_cells, (nr, nc))
                    push!(visited, (nr, nc))
                end
            end
        end

        cluster_pop < cfg.corridor_min_population && continue

        cluster_lat /= cluster_count
        cluster_lon /= cluster_count

        # Check growth trend: aggregate across all cluster cells for robustness
        growth_rate = 0.0
        old_pop_total = 0
        new_pop_total = 0
        for cell in cluster_cells
            haskey(pop_hist, cell) || continue
            hist = pop_hist[cell]
            length(hist) >= 2 || continue
            old_pop_total += hist[1]
            new_pop_total += hist[end]
        end
        if old_pop_total > 0
            growth_rate = (new_pop_total - old_pop_total) / old_pop_total
        elseif new_pop_total > 0
            growth_rate = 1.0  # new settlement (grew from zero)
        end
        # Also accept clusters that are populated even without recorded growth
        # (they may have existed from init and simply lack transit coverage)
        growth_rate = max(growth_rate, 0.0)

        push!(candidates, ((r, c), cluster_pop, growth_rate, cluster_lat, cluster_lon))
    end

    # Score and sort: population × (1 + growth_rate) × distance_to_center
    # Distance bonus rewards connecting far-away villages rather than suburban infill
    scored = [(cell, pop, growth, lat, lon,
               pop * (1.0 + growth) * haversine_km(lat, lon, cfg.center_lat, cfg.center_lon))
              for (cell, pop, growth, lat, lon) in candidates]
    sort!(scored, by=x -> -x[6])

    # Return without score column
    return [(s[1], s[2], s[3], s[4], s[5]) for s in scored]
end

"""
    _find_nearest_hub(model, lat, lon) -> Union{Tuple, Nothing}

Find the nearest transit hub for a corridor route endpoint.
Prefers train stations, falls back to highest-boarding bus stop within 5km.

Returns (node_id, lat, lon, name) or nothing.
"""
function _find_nearest_hub(model, lat::Float64, lon::Float64)
    cfg = model.config
    features = model.map_features
    transit = model.transit
    grid = model.zone_grid

    best_node = 0
    best_lat = 0.0
    best_lon = 0.0
    best_name = ""
    best_dist = 5.0  # max 5km search radius

    # Prefer train stations
    for pf in features.points
        pf.feature_type == :train_station || continue
        d = haversine_km(lat, lon, pf.lat, pf.lon)
        if d < best_dist
            gc = latlon_to_grid(grid, pf.lat, pf.lon)
            gc === nothing && continue
            nid = grid.parcels[gc...].nearest_node
            nid == 0 && continue
            best_dist = d
            best_node = nid
            best_lat = pf.lat
            best_lon = pf.lon
            best_name = isempty(pf.name) ? "Stacja" : pf.name
        end
    end

    # If no train station, use center node as hub
    if best_node == 0
        spatial_idx = model.spatial_index
        center_node = nearest_drive_node(spatial_idx, cfg.center_lat, cfg.center_lon)
        if center_node > 0
            best_node = center_node
            best_lat = cfg.center_lat
            best_lon = cfg.center_lon
            best_name = cfg.location_name
        end
    end

    best_node == 0 && return nothing
    return (best_node, best_lat, best_lon, best_name)
end

"""
    _corridor_target_cell(route, grid) -> Union{Tuple{Int,Int}, Nothing}

Find the grid cell of the corridor route's target village (the terminal stop
furthest from the first stop). Used for growth trend checking.
"""
function _corridor_target_cell(route::BusRoute, grid::ZoneGrid)
    isempty(route.stops) && return nothing
    # Last stop is the village terminal
    last_stop = route.stops[end]
    return latlon_to_grid(grid, last_stop.lat, last_stop.lon)
end
