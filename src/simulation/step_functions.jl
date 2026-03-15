"""
Agent and model step functions for the ABM simulation loop.
Each step represents 1 quarter (3 months).
"""

"""
    rebuild_cell_caches!(model)

Rebuild cached cell lists (residential_cells, work_cells) from current grid state.
Called at init and after land transitions to avoid scanning all 40k cells each step.
"""
function rebuild_cell_caches!(model)
    grid = model.zone_grid
    res = Tuple{Int,Int}[]
    work = Tuple{Int,Int}[]

    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix
        if has_use(mix, RESIDENTIAL)
            push!(res, (r, c))
        end
        if has_use(mix, SHOP) || has_use(mix, WORK) || has_use(mix, RESIDENTIAL)
            push!(work, (r, c))
        end
    end

    model.residential_cells = res
    model.work_cells = work
end

"""
    urban_agent_step!(agent, model)

Dispatch agent step based on agent type.
"""
function urban_agent_step!(agent, model)
    if agent isa Resident
        resident_step!(agent, model)
    elseif agent isa Business
        business_step!(agent, model)
    end
end

"""
    resident_step!(agent::Resident, model)

Per-step behavior for residents:
1. Update commute mode choice
2. Compute commute time
3. Compute satisfaction
4. Maybe relocate if unsatisfied
5. Increment time at location
"""
function resident_step!(agent::Resident, model)
    choose_commute_mode!(model, agent)
    agent.commute_time = compute_commute_time(model, agent)
    agent.satisfaction = compute_satisfaction(model, agent)
    maybe_relocate!(model, agent)

    # Track satisfaction on parcel for decline transitions (Phase 12F)
    # Exponential moving average: α=0.1 → slow decay, reflects recent history
    home = model.zone_grid.parcels[agent.home_zone...]
    home.last_satisfaction = 0.9 * home.last_satisfaction + 0.1 * agent.satisfaction

    # Increment years at location (1 step = 0.25 years)
    if model.step_count % 4 == 0
        agent.years_at_location += 1
    end
end

"""
    business_step!(agent::Business, model)

Per-step behavior for businesses:
1. Update revenue and hiring
"""
function business_step!(agent::Business, model)
    update_business!(model, agent)
end

"""
    urban_model_step!(model)

Per-step model-wide updates:
1. Update land values
2. Compute development pressure
3. Apply land transitions
4. Periodically re-optimize bus routes
5. Collect metrics
6. Maybe spawn new agents (population growth)
"""
function urban_model_step!(model)
    cfg = model.config
    grid = model.zone_grid
    model.step_count += 1

    # ── Timing accumulator (stored in model properties for export scripts) ──
    timings = model.step_timings
    empty!(timings)
    _t0() = time_ns()
    _dt(t0) = (time_ns() - t0) / 1e6  # milliseconds

    # Pre-compute neighborhood stats (single pass replaces 4+ radius scans)
    t = _t0()
    update_neighborhood_stats!(grid)
    timings[:neighborhood] = _dt(t)

    # Update congestion multipliers (BPR volume-delay, before agent steps)
    t = _t0()
    cong = model.congestion
    if cong !== nothing
        update_congestion!(cong, model)
    end
    timings[:congestion] = _dt(t)

    # Update economics — GPU-accelerated if Metal is available
    t = _t0()
    gpu = model.gpu_state
    if gpu !== nothing
        try
            sync_to_gpu!(gpu, grid)
            gpu_update_land_values!(gpu, cfg)
            gpu_update_dev_pressure!(gpu, cfg)
            sync_land_values_to_cpu!(grid, gpu)
            sync_dev_pressure_to_cpu!(grid, gpu)
        catch e
            @warn "GPU step failed, falling back to CPU" exception=e
            update_land_values!(grid, cfg)
            update_development_pressure!(grid, cfg)
        end
    else
        update_land_values!(grid, cfg)
        update_development_pressure!(grid, cfg)
    end
    timings[:economics_gpu] = _dt(t)

    # Track vacancy for decline transitions (Phase 12F)
    update_vacancy_tracking!(grid)
    t = _t0()
    n_transitions = apply_land_transitions!(grid, cfg)
    timings[:transitions] = _dt(t)

    # Rebuild cached cell lists only when land actually changed
    if n_transitions > 0
        rebuild_cell_caches!(model)
    end

    # Update cell capacities (densification of near-full high-pressure cells)
    update_capacities!(grid, cfg)

    # Cache settlement eligibility and attractiveness weights for growth + relocation
    model.settlement_eligible = compute_eligible_cells(grid, cfg)
    if !isempty(model.settlement_eligible)
        median_price = UrbanGrowth._median_land_value(grid, model.settlement_eligible)
        max_board = _max_stop_boardings(model)
        model.settlement_weights = compute_settlement_weights(
            grid, cfg, model.settlement_eligible, median_price, max_board)
    else
        model.settlement_weights = Float64[]
    end

    # Compute mode stability: fraction of agents with same mode as previous step
    mode_stability = _compute_mode_stability(model)
    model.mode_stability = mode_stability

    # Bus route optimization (gated by timing AND stability AND transport mode)
    # In :growth mode, routes stay frozen from init bootstrap — skip optimization.
    is_optim_step = model.step_count % cfg.bus_reoptimize_interval == 0 && model.step_count > 0
    is_bootstrap = model.transit.optimization_count == 0
    is_stable = mode_stability >= cfg.mode_stability_threshold
    did_reevaluate = false

    if cfg.transport_mode == :full && is_optim_step && (is_bootstrap || is_stable)
        t = _t0()
        routes_changed = optimize_routes!(model)
        timings[:route_optim] = _dt(t)

        if routes_changed
            t = _t0()
            # Recompute walking sheds after route changes (stop locations may differ)
            compute_all_walking_sheds!(model)
            timings[:walking_sheds] = _dt(t)

            t = _t0()
            # Rebuild transit graph for transfer-based journey planning
            model.transit_graph = build_transit_graph(model)
            precompute_transit_matrix!(model)
            timings[:transit_graph] = _dt(t)

            # Rebuild step caches after route changes
            _rebuild_step_caches!(model)

            # ── Re-evaluate agents on new routes ──────────────────────────
            # Reset counters (they reflect OLD routes from agent steps)
            # then re-run mode choice so boarding data reflects NEW routes
            t = _t0()
            for route in model.transit.routes
                for stop in route.stops
                    stop.daily_boardings = 0.0
                    stop.daily_alightings = 0.0
                end
            end
            for agent in allagents(model)
                agent isa Resident || continue
                choose_commute_mode!(model, agent)
                agent.commute_time = compute_commute_time(model, agent)
                agent.satisfaction = compute_satisfaction(model, agent)
            end
            timings[:reevaluation] = _dt(t)
            did_reevaluate = true
        else
            @info "Routes unchanged, skipping re-evaluation"
        end
    elseif cfg.transport_mode == :full && is_optim_step && !is_stable
        @info "Skipped route optimization (mode stability too low)" mode_stability=round(mode_stability, digits=3) threshold=cfg.mode_stability_threshold
    end

    # ── Population growth: two-pool lifecycle (Phase 18) ────────────────────
    # Young agents spawn on overcrowding, settle, construct if needed.
    # Mature agents form the stable population; GC merges free slots.
    # Weight stays constant (no exponential inflation).
    t = _t0()
    rng = abmrng(model)

    # Reset per-step counters
    model.constructions_this_step = 0
    model.merges_this_step = 0

    # Phase 1: Count pools and total weighted population
    n_young = 0
    n_mature = 0
    total_weighted_pop = 0.0
    for a in allagents(model)
        a isa Resident || continue
        if a.maturity == :young
            n_young += 1
        else
            n_mature += 1
        end
        total_weighted_pop += a.weight
    end

    # Phase 2: Compute spawn count
    desired_growth = max(1, round(Int, total_weighted_pop * cfg.growth_rate_per_step))
    n_to_spawn = min(desired_growth, cfg.max_young - n_young)
    n_to_spawn = max(0, n_to_spawn)

    # Phase 3: Spawn young agents with construction support
    eligible = model.settlement_eligible
    settle_weights = model.settlement_weights
    work_zones = model.work_cells

    # Pre-compute work zone attractions for gravity-model assignment
    # (same logic as place_residents! — jobs × land use mix)
    work_attraction = Float64[]
    for (r, c) in work_zones
        mix = grid.parcels[r, c].land_mix
        jobs = grid.parcels[r, c].jobs
        attr = (jobs + 1) * (fraction(mix, SHOP) + fraction(mix, WORK) + 0.1)
        push!(work_attraction, attr)
    end

    # Build construction sites cache (only compute once if needed)
    construction_sites = nothing  # lazy init

    # Make mutable copies for capacity tracking within this step
    local_eligible = copy(eligible)
    local_weights = copy(settle_weights)
    constructions_count = 0

    for _ in 1:n_to_spawn
        home = nothing

        # Assign household type and location preference (type-conditioned)
        ht = _random_household_type(rng, cfg)
        pref = _random_location_preference(rng, ht)

        # Try settlement-eligible cells first, with preference-adjusted weights
        if !isempty(local_eligible) && !isempty(local_weights)
            # Apply preference adjustment on a temporary copy
            adj_weights = copy(local_weights)
            adjust_weights_for_preference!(adj_weights, local_eligible, grid, pref)

            idx = sample_weighted(rng, adj_weights)
            candidate = local_eligible[idx]
            parcel = grid.parcels[candidate...]

            if parcel.population < parcel.capacity
                home = candidate

                # Remove from eligible set if now at capacity
                if parcel.population + 1 >= parcel.capacity
                    deleteat!(local_eligible, idx)
                    deleteat!(local_weights, idx)
                    if !isempty(local_weights)
                        total_w = sum(local_weights)
                        total_w > 0.0 && (local_weights ./= total_w)
                    end
                end
            end
        end

        # If no capacity available, try construction
        if home === nothing
            if construction_sites === nothing
                construction_sites = find_construction_sites(grid, cfg)
            end

            if !isempty(construction_sites)
                # Pick the best available construction site
                site_cell, site_score = popfirst!(construction_sites)
                event = execute_construction!(grid, cfg, site_cell, model.step_count)
                push!(model.construction_events, event)
                constructions_count += 1
                home = site_cell

                # The newly constructed cell is now eligible
                # (capacity was just created by execute_construction!)
            end
        end

        # If still no home (no construction sites either), skip this agent
        home === nothing && continue

        # Gravity-model work zone: closer employment centers more likely
        home_parcel = grid.parcels[home...]
        work = if isempty(work_zones)
            home
        else
            _gravity_sample_work(rng, home_parcel, work_zones, work_attraction, grid)
        end

        pos = random_position(model)
        agent = add_agent!(pos, Resident, model;
            income = 2500.0 + 5000.0 * rand(rng),
            home_zone = home,
            work_zone = work,
            satisfaction = 0.5,
            commute_mode = :car,
            commute_time = 30.0,
            years_at_location = 0,
            cached_commute_km = 0.0,
            prev_commute_mode = :none,
            weight = 1.0,
            maturity = :young,
            settled_step = model.step_count,
            location_preference = pref,
            household_type = ht
        )
        compute_commute_distance!(model, agent)
        grid.parcels[home...].population += 1
    end

    model.constructions_this_step = constructions_count

    # Rebuild cell caches if construction changed land use
    if constructions_count > 0
        rebuild_cell_caches!(model)
    end

    # Phase 4: Promote young → mature (every step, when room exists)
    promote_young_agents!(model)

    # Phase 4b: GC merge (periodically — frees mature slots for future promotions)
    if model.step_count % cfg.merge_interval == 0
        n_merged = merge_similar_agents!(model)
        model.merges_this_step = n_merged
    end

    # Phase 4c: Overflow growth — when growth is desired but both pools
    # are full, apply controlled weight growth to mature agents.
    # This is a pressure-release valve: the lifecycle handles growth when
    # pools have room, but when they stall (merges exhausted, all slots taken),
    # weight growth keeps population advancing rather than flatting.
    # Population is distributed spatially via settlement weights so the
    # density map still shows realistic expansion patterns.
    #
    # Note: check desired_growth (what we wanted) not n_to_spawn (clamped to 0
    # when young pool is full). Without this, growth flatlines permanently once
    # both pools fill.
    if desired_growth > 0
        # Recount pools after merge/promote (which may have freed some slots)
        n_young_now = 0
        n_mature_now = 0
        for a in allagents(model)
            a isa Resident || continue
            if a.maturity == :young; n_young_now += 1; else; n_mature_now += 1; end
        end

        if n_young_now >= cfg.max_young && n_mature_now >= cfg.max_mature
            # Both pools full — grow weights for continued population expansion.
            # Weight capped at 50× initial to prevent exponential blowup on
            # long runs. At 1%/step this allows ~400 steps of overflow before
            # hitting the ceiling — enough for any realistic simulation.
            growth_factor = 1.0 + cfg.growth_rate_per_step
            max_weight = 50.0  # absolute ceiling per agent
            total_delta_pop = 0
            for agent in allagents(model)
                agent isa Resident || continue
                agent.maturity == :mature || continue  # only mature weights grow
                agent.weight >= max_weight && continue  # at ceiling — skip
                old_w = agent.weight
                agent.weight = min(agent.weight * growth_factor, max_weight)
                total_delta_pop += round(Int, agent.weight - old_w)
            end

            # Distribute population growth spatially via settlement weights
            if total_delta_pop > 0 && !isempty(eligible) && !isempty(settle_weights)
                total_w = sum(settle_weights)
                if total_w > 0.0
                    remainder = total_delta_pop
                    for (i, (r, c)) in enumerate(eligible)
                        cell_pop = round(Int, total_delta_pop * settle_weights[i] / total_w)
                        cell_pop <= 0 && continue
                        grid.parcels[r, c].population += cell_pop
                        remainder -= cell_pop
                    end
                    if remainder > 0
                        _, best_i = findmax(settle_weights)
                        (r, c) = eligible[best_i]
                        grid.parcels[r, c].population += remainder
                    end
                end
            elseif total_delta_pop > 0
                # Fallback: distribute to residential cells uniformly
                residential = model.residential_cells
                if !isempty(residential)
                    per_cell = max(1, total_delta_pop ÷ length(residential))
                    for (r, c) in residential
                        grid.parcels[r, c].population += per_cell
                    end
                end
            end
        end
    end

    timings[:growth] = _dt(t)

    # ── Commercial construction (Phase 20A) ──────────────────────────────
    # Check for underserved population clusters and build SHOP cells.
    # Runs every commercial_check_interval steps (same cadence as route optimization).
    model.commercial_constructions_this_step = 0
    if model.step_count % cfg.commercial_check_interval == 0
        t = _t0()
        commercial_candidates = detect_commercial_demand(grid, cfg)
        n_commercial = min(length(commercial_candidates), cfg.commercial_max_per_step)
        for i in 1:n_commercial
            cell, tier = commercial_candidates[i]
            event = execute_commercial_construction!(grid, cfg, cell, tier, model.step_count)
            push!(model.construction_events, event)
            model.commercial_constructions_this_step += 1
        end
        if n_commercial > 0
            rebuild_cell_caches!(model)  # updates model.work_cells with new SHOP cells
        end
        timings[:commercial] = _dt(t)
    end

    # Collect metrics
    t = _t0()
    collect_metrics!(model)
    timings[:metrics] = _dt(t)

    # Snapshot boarding counters for JSON export (which runs after step completes),
    # then reset live counters for next step's agent accumulation.
    # When re-evaluation just ran, counters hold fresh ridership data — snapshot those too.
    for route in model.transit.routes
        for stop in route.stops
            stop.export_boardings = stop.daily_boardings
            stop.export_alightings = stop.daily_alightings
        end
    end
    if !did_reevaluate
        for route in model.transit.routes
            for stop in route.stops
                stop.daily_boardings = 0.0
                stop.daily_alightings = 0.0
            end
        end
    end
end

"""
    _max_stop_boardings(model) -> Float64

Maximum daily boardings across all active stops. Used for transit quality
normalization in settlement weight computation.
"""
function _max_stop_boardings(model)::Float64
    max_b = 0.0
    for route in model.transit.routes
        route.active || continue
        for stop in route.stops
            stop.daily_boardings > max_b && (max_b = stop.daily_boardings)
        end
    end
    return max_b
end

"""
    _compute_mode_stability(model) -> Float64

Fraction of agents whose commute_mode is the same as prev_commute_mode.
New agents (prev_commute_mode == :none) are excluded from the count.
Returns 1.0 if no trackable agents exist (allows optimization to proceed).
"""
function _compute_mode_stability(model)
    total = 0.0
    stable = 0.0
    for agent in allagents(model)
        agent isa Resident || continue
        agent.prev_commute_mode == :none && continue  # skip new agents
        total += agent.weight
        agent.commute_mode == agent.prev_commute_mode && (stable += agent.weight)
    end
    return total > 0.0 ? stable / total : 1.0
end
