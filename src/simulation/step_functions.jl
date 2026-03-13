"""
Agent and model step functions for the ABM simulation loop.
Each step represents 1 quarter (3 months).
"""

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

    # Update economics — GPU-accelerated if Metal is available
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
    apply_land_transitions!(grid, cfg)

    # Bus route optimization (every bus_reoptimize_interval steps = annually)
    if model.step_count % cfg.bus_reoptimize_interval == 0 && model.step_count > 0
        optimize_routes!(model)
    end

    # Population growth: add a few new residents per step
    # ~1-2% annual growth rate for peri-urban area near Poznań
    # (GUS data: gmina Pobiedziska grew ~2%/year 2010-2020)
    growth_per_step = max(1, round(Int, nagents(model) * 0.005))
    rng = abmrng(model)
    for _ in 1:growth_per_step
        # New resident at random residential zone (uses fractional threshold)
        grid = model.zone_grid
        residential = [(r, c) for r in 1:grid.rows, c in 1:grid.cols
                       if has_use(grid.parcels[r, c].land_mix, RESIDENTIAL)]
        isempty(residential) && continue

        home = residential[rand(rng, 1:length(residential))]
        work_zones = [(r, c) for r in 1:grid.rows, c in 1:grid.cols
                      if has_use(grid.parcels[r, c].land_mix, SHOP) ||
                         has_use(grid.parcels[r, c].land_mix, WORK) ||
                         has_use(grid.parcels[r, c].land_mix, RESIDENTIAL)]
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

    # Collect metrics
    collect_metrics!(model)
end
