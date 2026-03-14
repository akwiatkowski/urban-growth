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

    # Population growth: add new residents per step, or increase weights if at cap.
    # Default ~0.5% per quarter ≈ 2% annual for peri-urban area near Poznań
    # (GUS data: gmina Pobiedziska grew ~2%/year 2010-2020)
    t = _t0()
    rng = abmrng(model)

    # Count current residents
    n_residents = 0
    for a in allagents(model)
        a isa Resident && (n_residents += 1)
    end

    # Settlement-weighted growth: use cached eligible cells and attractiveness weights
    eligible = model.settlement_eligible
    settle_weights = model.settlement_weights

    if cfg.max_agents > 0 && n_residents >= cfg.max_agents
        # At agent cap: increase weights instead of spawning new agents.
        # Distribute population growth proportionally to settlement weights.
        growth_factor = 1.0 + cfg.growth_rate_per_step
        for agent in allagents(model)
            agent isa Resident || continue
            old_w = agent.weight
            agent.weight *= growth_factor
            delta_pop = round(Int, agent.weight - old_w)
            if delta_pop > 0
                grid.parcels[agent.home_zone...].population += delta_pop
            end
        end
    else
        # Normal spawning path — weighted settlement sampling
        growth_per_step = max(1, round(Int, n_residents * cfg.growth_rate_per_step))
        work_zones = model.work_cells

        if cfg.max_agents > 0
            growth_per_step = min(growth_per_step, cfg.max_agents - n_residents)
        end

        # Make mutable copies for capacity tracking within this step
        local_eligible = copy(eligible)
        local_weights = copy(settle_weights)

        for _ in 1:growth_per_step
            # Fallback to residential_cells if no eligible settlement cells
            if isempty(local_eligible) || isempty(local_weights)
                residential = model.residential_cells
                isempty(residential) && continue
                home = residential[rand(rng, 1:length(residential))]
            else
                # Weighted sampling from settlement-eligible cells
                idx = sample_weighted(rng, local_weights)
                home = local_eligible[idx]

                # Remove cell from eligible set if at capacity
                parcel = grid.parcels[home...]
                if parcel.population + 1 >= parcel.capacity
                    deleteat!(local_eligible, idx)
                    deleteat!(local_weights, idx)
                    # Re-normalize weights
                    if !isempty(local_weights)
                        total_w = sum(local_weights)
                        total_w > 0.0 && (local_weights ./= total_w)
                    end
                end
            end

            work = isempty(work_zones) ? home : work_zones[rand(rng, 1:length(work_zones))]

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
                weight = 1.0
            )
            compute_commute_distance!(model, agent)
            grid.parcels[home...].population += 1
        end
    end
    timings[:growth] = _dt(t)

    # Collect metrics
    t = _t0()
    collect_metrics!(model)
    timings[:metrics] = _dt(t)

    # Reset per-stop boarding/alighting counters AFTER model step completes.
    # Skip if re-evaluation already reset+repopulated counters with fresh data.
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
