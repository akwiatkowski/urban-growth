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

    # Reset per-stop boarding/alighting counters for this step
    for route in model.transit.routes
        for stop in route.stops
            stop.daily_boardings = 0.0
            stop.daily_alightings = 0.0
        end
    end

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

    # Bus route optimization (every bus_reoptimize_interval steps = annually)
    if model.step_count % cfg.bus_reoptimize_interval == 0 && model.step_count > 0
        t = _t0()
        optimize_routes!(model)
        timings[:route_optim] = _dt(t)

        t = _t0()
        # Recompute walking sheds after route changes (stop locations may differ)
        compute_all_walking_sheds!(model)
        timings[:walking_sheds] = _dt(t)

        t = _t0()
        # Rebuild transit graph for transfer-based journey planning
        model.transit_graph = build_transit_graph(model)
        timings[:transit_graph] = _dt(t)
    end

    # Population growth: add a few new residents per step
    # Default ~0.5% per quarter ≈ 2% annual for peri-urban area near Poznań
    # (GUS data: gmina Pobiedziska grew ~2%/year 2010-2020)
    t = _t0()
    growth_per_step = max(1, round(Int, nagents(model) * cfg.growth_rate_per_step))
    rng = abmrng(model)

    # Use cached cell lists instead of scanning all 40k cells each iteration
    residential = model.residential_cells
    work_zones = model.work_cells

    for _ in 1:growth_per_step
        isempty(residential) && continue

        home = residential[rand(rng, 1:length(residential))]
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
            cached_commute_km = 0.0
        )
        compute_commute_distance!(model, agent)
        grid.parcels[home...].population += 1
    end
    timings[:growth] = _dt(t)

    # Collect metrics
    t = _t0()
    collect_metrics!(model)
    timings[:metrics] = _dt(t)
end
