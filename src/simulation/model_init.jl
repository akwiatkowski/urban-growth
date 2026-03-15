"""
Model initialization: creates the ABM with OSM space, zone grid, agents, and transit system.
"""

using Agents
using Random

"""
    _random_household_type(rng, cfg) -> Symbol

Assign a household type using cumulative distribution from config shares.
Four types: young_professional (25%), family (35%), couple (20%), retiree (20%).
"""
function _random_household_type(rng, cfg::SimConfig)::Symbol
    r = rand(rng)
    c1 = cfg.demo_share_young_professional
    c2 = c1 + cfg.demo_share_family
    c3 = c2 + cfg.demo_share_couple
    if r < c1
        return :young_professional
    elseif r < c2
        return :family
    elseif r < c3
        return :couple
    else
        return :retiree
    end
end

"""
    _random_location_preference(rng, household_type) -> Symbol

Assign location preference conditioned on household type.
Young professionals prefer urban, families prefer suburban/village,
retirees prefer village (quiet, green).

| Type               | Urban | Suburban | Village |
|--------------------|-------|----------|---------|
| young_professional | 60%   | 30%     | 10%     |
| family             | 10%   | 50%     | 40%     |
| couple             | 30%   | 50%     | 20%     |
| retiree            | 15%   | 35%     | 50%     |
"""
function _random_location_preference(rng, household_type::Symbol)
    r = rand(rng)
    if household_type == :young_professional
        return r < 0.60 ? :urban : r < 0.90 ? :suburban : :village
    elseif household_type == :family
        return r < 0.10 ? :urban : r < 0.60 ? :suburban : :village
    elseif household_type == :retiree
        return r < 0.15 ? :urban : r < 0.50 ? :suburban : :village
    else  # :couple (baseline)
        return r < 0.30 ? :urban : r < 0.80 ? :suburban : :village
    end
end

# Legacy overload for backward compatibility (uses flat distribution)
function _random_location_preference(rng)
    r = rand(rng)
    if r < 0.3
        return :urban
    elseif r < 0.8
        return :suburban
    else
        return :village
    end
end

"""
    initialize_model(; seed=42, cfg=nothing, location="pobiedziska") -> AgentBasedModel

Build the complete simulation model:
1. Load OSM data → create OpenStreetMapSpace
2. Download walk network
3. Create zone grid overlay (with buildings + POIs)
4. Build spatial index
5. Place agents using gravity OD model
6. Compute graph-based commute distances
7. Initialize land values and transit system

The `location` parameter selects which `locations/<location>.yml` to load.
Ignored if `cfg` is provided explicitly.
"""
function initialize_model(; seed::Int=42, cfg::Union{SimConfig,Nothing}=nothing,
                            location::String="pobiedziska")
    rng = Random.MersenneTwister(seed)

    # Clear SSSP cache from previous model runs (avoids stale graph data)
    clear_sssp_cache!()

    if cfg === nothing
        cfg = load_config(location)
    end

    # Download/load OSM data
    osm_path = download_osm_data(cfg)

    # Download walk network (separate file with pedestrian paths)
    walk_path = download_walk_network(cfg)

    # Create the Agents.jl OpenStreetMap space (uses drive network)
    space = OpenStreetMapSpace(osm_path)

    # Load both graph types for routing
    osm_graph_drive = load_osm_graph(osm_path)
    osm_graph_walk = load_osm_graph(walk_path)

    # Build bus-suitable weight matrix: blocks unclassified/service/track roads
    # so bus routes only use proper public roads (primary → residential)
    bus_weights = build_bus_weights(osm_graph_drive)

    @info "Graphs loaded" drive_nodes=length(osm_graph_drive.nodes) walk_nodes=length(osm_graph_walk.nodes)

    # Create ABM with both agent types
    model = StandardABM(
        Union{Resident, Business}, space;
        agent_step! = urban_agent_step!,
        model_step! = urban_model_step!,
        rng = rng,
        warn = false,
        properties = Dict(
            :config => cfg,
            :zone_grid => nothing,          # set after creation
            :transit => TransitSystem(),
            :step_count => 0,
            :osm_graph_drive => osm_graph_drive,
            :osm_graph_walk => osm_graph_walk,
            :spatial_index => nothing,      # set after grid creation
            :gpu_state => nothing,         # set if Metal GPU available
            :map_features => MapFeatures(),   # geographic features (water, forests, railways, etc.)
            :walking_sheds => WalkingShedMap(),  # network-based stop catchments
            :transit_graph => TransitGraph(),     # multi-route journey planning graph
            :transit_time_matrix => Matrix{Float64}(undef, 0, 0),   # precomputed all-pairs transit times
            :transit_transfer_matrix => Matrix{Int}(undef, 0, 0),   # precomputed transfer counts
            :road_segments => RoadSegment[],      # classified road network for rendering
            :initial_land_mixes => nothing,  # snapshot at t=0 for land use change map
            :residential_cells => Tuple{Int,Int}[],  # cached, rebuilt on transitions
            :work_cells => Tuple{Int,Int}[],         # cached, rebuilt on transitions
            :step_timings => Dict{Symbol, Float64}(),  # per-phase timing (ms)
            :bus_weights => bus_weights,       # filtered weight matrix for bus routing
            :congestion => nothing,  # CongestionState, set after grid creation
            :mode_stability => 0.0,  # fraction of agents with unchanged mode this step
            :cached_avg_peak_freq => 0.0,     # cached per-step average peak frequency
            :cached_stop_walk_km => Dict{Tuple{Int,Int}, Float64}(),  # zone → nearest stop walk km
            :_last_transit_result => nothing,  # cached transit_travel_time result for bus usage recording
            :stop_lookup => Dict{Int, Vector{BusStop}}(),  # node_id → stops for O(1) lookup
            :settlement_eligible => Tuple{Int,Int}[],  # cells eligible for new settlement
            :settlement_weights => Float64[],           # attractiveness weights for eligible cells
            :construction_events => ConstructionEvent[],  # cumulative log of all construction events
            :constructions_this_step => 0,               # counter reset each step
            :merges_this_step => 0,                      # counter reset each step
            :commercial_constructions_this_step => 0,    # SHOP constructions this step (Phase 20A)
            :municipal_revenue => 0.0,                   # annual municipal revenue (Phase 20B)
            :municipal_property_tax => 0.0,              # annual property tax component
            :municipal_income_tax => 0.0,                # annual income tax component
            :merge_pressure_steps => 0,                  # consecutive steps at ≥80% pool pressure
            :population_history => Dict{Tuple{Int,Int}, Vector{Int}}(),  # per-cell population snapshots for growth trend detection
            :metrics_history => Dict{Symbol, Vector{Float64}}(
                :population => Float64[],
                :avg_commute => Float64[],
                :transit_ridership => Float64[],
                :sprawl_index => Float64[],
                :avg_satisfaction => Float64[],
                :commercial_zones => Float64[],
                :residential_zones => Float64[],
                :bus_routes_active => Float64[],
                :mode_car => Float64[],
                :mode_bus => Float64[],
                :mode_walk => Float64[],
                :mode_cycle => Float64[],
                :mode_train => Float64[],
                :energy_total => Float64[],
                :energy_per_capita => Float64[],
                :energy_car => Float64[],
                :energy_bus => Float64[],
                :energy_train => Float64[],
                :energy_transit => Float64[],
                :energy_walk => Float64[],
                :energy_cycle => Float64[],
                :energy_active => Float64[],
                :congestion_inner => Float64[],   # V/C ratio ring 0 (0-1km)
                :congestion_outer => Float64[],   # V/C ratio ring 3 (5+km)
                :mode_stability => Float64[],     # fraction of agents with stable mode
                :bus_budget_effective => Float64[],  # actual budget used (may be dynamic)
                :capacity_utilization => Float64[],   # avg occupancy/capacity for residential
                :eligible_cells => Float64[],          # count of settlement-eligible cells
                :young_agents => Float64[],            # count of young agents (Phase 18)
                :mature_agents => Float64[],           # count of mature agents (Phase 18)
                :constructions => Float64[],           # construction events this step (Phase 18)
                :merges => Float64[],                  # agent merges this step (Phase 18)
                :commercial_constructions => Float64[],  # SHOP constructions this step (Phase 20A)
                :municipal_revenue => Float64[],         # annual municipal revenue (Phase 20B)
                :municipal_property_tax => Float64[],    # annual property tax (Phase 20B)
                :municipal_income_tax => Float64[],      # annual income tax (Phase 20B)
                :transit_budget_computed => Float64[],    # computed transit budget (Phase 20B)
                :demo_young_professional => Float64[],   # household type counts (Phase 20C)
                :demo_family => Float64[],
                :demo_couple => Float64[],
                :demo_retiree => Float64[],
            ),
        )
    )

    # Download comprehensive geographic features (water, forests, railways, etc.)
    features = download_map_features(cfg)
    model.map_features = features

    # Parse classified road segments from raw OSM JSON for rendering
    model.road_segments = parse_road_segments(osm_path)

    # Create zone grid (building data + POIs loaded inside)
    grid = create_zone_grid(cfg, osm_graph_drive)
    model.zone_grid = grid

    # Snapshot initial land mix state for land use change tracking
    initial_mixes = Matrix{LandMix}(undef, grid.rows, grid.cols)
    for r in 1:grid.rows, c in 1:grid.cols
        initial_mixes[r, c] = grid.parcels[r, c].land_mix
    end
    model.initial_land_mixes = initial_mixes

    # Pre-compute static spatial fields (distance to center, school proximity, train access)
    precompute_static_fields!(grid, cfg, features)

    # Initialize cell capacities (derived from building stock or distance-based fallback)
    initialize_capacities!(grid, cfg)

    # Initialize congestion model (ring-based capacity from road network)
    model.congestion = init_congestion(grid, cfg)

    # Build spatial index for proximity queries (including walk graph for walking sheds)
    spatial_idx = build_spatial_index(grid, osm_graph_drive; osm_graph_walk=osm_graph_walk)
    model.spatial_index = spatial_idx

    # Initialize Metal GPU acceleration if available
    if GPU_AVAILABLE
        try
            gpu = build_gpu_state(grid, cfg)
            model.gpu_state = gpu
            @info "GPU acceleration enabled (Metal)" grid_size=(grid.rows, grid.cols)
        catch e
            @warn "GPU init failed, using CPU" exception=e
        end
    end

    # Build cached cell lists for fast agent spawning
    rebuild_cell_caches!(model)

    # When using buildings: override agent counts from building-derived population
    if cfg.use_osm_buildings
        total_pop = sum(grid.parcels[r, c].population for r in 1:grid.rows, c in 1:grid.cols)
        total_jobs = sum(grid.parcels[r, c].jobs for r in 1:grid.rows, c in 1:grid.cols)

        # 1 agent per ~10 real people (agent = household/firm)
        agent_scale = 10
        cfg.initial_residents = max(50, total_pop ÷ agent_scale)
        cfg.initial_businesses = max(10, total_jobs ÷ (agent_scale * 10))

        @info "Agent counts from buildings" total_pop total_jobs residents=cfg.initial_residents businesses=cfg.initial_businesses
    end

    # Compute initial agent weight when agent cap is active (Part 3C)
    # If initial_residents exceeds max_agents, each agent represents multiple households.
    initial_weight = 1.0
    if cfg.max_agents > 0 && cfg.initial_residents > cfg.max_agents
        initial_weight = cfg.initial_residents / cfg.max_agents
        @info "Agent cap active" max_agents=cfg.max_agents original_residents=cfg.initial_residents weight=round(initial_weight, digits=2)
        cfg.initial_residents = cfg.max_agents
    end

    # Initialize land values (GPU path if available)
    if model.gpu_state !== nothing
        try
            sync_to_gpu!(model.gpu_state, grid)
            gpu_update_land_values!(model.gpu_state, cfg)
            sync_land_values_to_cpu!(grid, model.gpu_state)
        catch e
            @warn "GPU init land values failed, using CPU" exception=e
            update_land_values!(grid, cfg)
        end
    else
        update_land_values!(grid, cfg)
    end

    # Place resident agents (gravity-weighted OD)
    place_residents!(model, cfg, rng; weight=initial_weight)

    # Place business agents
    place_businesses!(model, cfg, rng)

    # Initial bus route optimization — so routes exist from step 1
    # (previously routes only appeared at step 4 when bus_reoptimize_interval triggered)
    optimize_routes!(model)
    compute_all_walking_sheds!(model)
    model.transit_graph = build_transit_graph(model)
    precompute_transit_matrix!(model)

    # Cache per-step constants (peak frequency, stop walk distances, stop lookup)
    _rebuild_step_caches!(model)

    # Compute initial commute distances for all residents (graph-based, cached)
    _init_commute_distances!(model)

    @info "Model initialized" residents=cfg.initial_residents businesses=cfg.initial_businesses grid_size=(grid.rows, grid.cols)

    return model
end

"""
    _rebuild_step_caches!(model)

Rebuild per-step caches after transit graph changes:
- Average peak frequency (used 400K+ times/step via _average_peak_frequency)
- Per-zone nearest stop walk distances (used per bus agent)
- Stop lookup dict (node_id → BusStop vector, for O(1) boarding recording)
"""
function _rebuild_step_caches!(model)
    # Cache average peak frequency (same for all agents within a step)
    model.cached_avg_peak_freq = _average_peak_frequency(model)

    # Cache nearest stop walk distances per zone
    sheds = model.walking_sheds
    walk_cache = Dict{Tuple{Int,Int}, Float64}()
    if !isempty(sheds)
        # For each zone that appears in any shed, find the minimum walk distance
        for (node_id, shed_cells) in sheds
            node_id < 0 && continue  # skip train station sheds
            for (zone, d_km) in shed_cells
                prev = get(walk_cache, zone, Inf)
                d_km < prev && (walk_cache[zone] = d_km)
            end
        end
    end
    model.cached_stop_walk_km = walk_cache

    # Build stop lookup: node_id → Vector{BusStop} for O(1) recording
    stop_lookup = Dict{Int, Vector{BusStop}}()
    for route in model.transit.routes
        route.active || continue
        for stop in route.stops
            if haskey(stop_lookup, stop.node_id)
                push!(stop_lookup[stop.node_id], stop)
            else
                stop_lookup[stop.node_id] = [stop]
            end
        end
    end
    model.stop_lookup = stop_lookup
end

"""
    _init_commute_distances!(model)

Compute graph-based commute distances for all residents. Done once at init.
Subsequent updates happen only on relocation.
"""
function _init_commute_distances!(model)
    n = 0
    for agent in allagents(model)
        agent isa Resident || continue
        compute_commute_distance!(model, agent)
        n += 1
    end
    @info "Commute distances computed" agents=n
end

"""
    place_residents!(model, cfg, rng)

Place initial residents using a gravity model for work zone assignment:
  weight = (jobs + 1) × (shop_frac + work_frac) / (1 + d²)

This produces realistic OD patterns where residents commute to nearby
employment centers rather than random zones.
"""
function place_residents!(model, cfg::SimConfig, rng; weight::Float64=1.0)
    grid = model.zone_grid

    # Collect residential zones with placement weights
    residential_zones = Tuple{Int,Int}[]
    weights = Float64[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if has_use(p.land_mix, RESIDENTIAL) || has_use(p.land_mix, SHOP)
            push!(residential_zones, (r, c))
            if cfg.use_osm_buildings && p.population > 0
                push!(weights, Float64(p.population))
            else
                push!(weights, 1.0 / (1.0 + p.distance_to_center_km))
            end
        end
    end

    if isempty(residential_zones)
        @warn "No residential zones found, placing agents randomly"
        for _ in 1:cfg.initial_residents
            pos = random_position(model)
            ht = _random_household_type(rng, cfg)
            add_agent!(pos, Resident, model;
                income = 3000.0 + 4000.0 * rand(rng),
                home_zone = (1, 1),
                work_zone = (1, 1),
                satisfaction = 0.5,
                commute_mode = :car,
                commute_time = 30.0,
                years_at_location = rand(rng, 0:10),
                cached_commute_km = 0.0,
                prev_commute_mode = :none,
                weight = weight,
                maturity = :mature,
                settled_step = 0,
                location_preference = _random_location_preference(rng, ht),
                household_type = ht
            )
        end
        return
    end

    # Normalize weights
    total_w = sum(weights)
    weights ./= total_w

    # Build gravity-weighted work zone candidates
    # weight = (jobs + 1) × (shop_frac + work_frac)
    # Precompute work zone weights (distance applied per-resident)
    work_zones = Tuple{Int,Int}[]
    work_attraction = Float64[]
    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix
        if has_use(mix, SHOP) || has_use(mix, WORK) || has_use(mix, RESIDENTIAL)
            jobs = grid.parcels[r, c].jobs
            attr = (jobs + 1) * (fraction(mix, SHOP) + fraction(mix, WORK) + 0.1)
            push!(work_zones, (r, c))
            push!(work_attraction, attr)
        end
    end
    isempty(work_zones) && (work_zones = residential_zones; work_attraction = ones(length(residential_zones)))

    # Track remaining capacity per zone for capacity-aware placement
    remaining_cap = Dict{Tuple{Int,Int}, Int}()
    for (r, c) in residential_zones
        p = grid.parcels[r, c]
        remaining_cap[(r, c)] = max(0, p.capacity - p.population)
    end

    for _ in 1:cfg.initial_residents
        # Pick home zone weighted by population/centrality, respecting capacity
        zone_idx = sample_weighted(rng, weights)
        home = residential_zones[zone_idx]

        # If at capacity, try a few alternatives
        pop_delta = round(Int, weight)
        if get(remaining_cap, home, 0) < pop_delta
            found = false
            for _ in 1:5
                zone_idx = sample_weighted(rng, weights)
                home = residential_zones[zone_idx]
                if get(remaining_cap, home, 0) >= pop_delta
                    found = true
                    break
                end
            end
            # If still full, place anyway (overflow is acceptable at init)
            !found && (home = residential_zones[zone_idx])
        end

        home_parcel = grid.parcels[home...]

        # Pick work zone with gravity model: attraction / (1 + d²)
        work = _gravity_sample_work(rng, home_parcel, work_zones, work_attraction, grid)

        income = 2500.0 + 5000.0 * rand(rng)
        pos = random_position(model)
        ht = _random_household_type(rng, cfg)

        add_agent!(pos, Resident, model;
            income = income,
            home_zone = home,
            work_zone = work,
            satisfaction = 0.5,
            commute_mode = rand(rng) < 0.8 ? :car : :bus,
            commute_time = 30.0,
            years_at_location = rand(rng, 0:10),
            cached_commute_km = 0.0,  # computed after placement
            prev_commute_mode = :none,
            weight = weight,
            maturity = :mature,
            settled_step = 0,
            location_preference = _random_location_preference(rng, ht),
            household_type = ht
        )

        grid.parcels[home...].population += pop_delta
        remaining_cap[home] = get(remaining_cap, home, 0) - pop_delta
    end
end

"""
    _gravity_sample_work(rng, home_parcel, work_zones, work_attraction, grid) -> Tuple{Int,Int}

Sample a work zone using the gravity model:
  P(work=j) ∝ attraction[j] / (1 + d(home, j)²)

where d is the haversine distance in km. This produces realistic commute
patterns — most people work near home, but some commute to distant employment centers.
"""
function _gravity_sample_work(rng, home_parcel, work_zones, work_attraction, grid)
    # Compute gravity weights for a sample of candidates (avoid O(n) for all zones)
    n_candidates = min(50, length(work_zones))
    indices = rand(rng, 1:length(work_zones), n_candidates)

    total_weight = 0.0
    cum_weights = Vector{Float64}(undef, n_candidates)

    for (i, idx) in enumerate(indices)
        wz = work_zones[idx]
        wp = grid.parcels[wz...]
        d = haversine_km(home_parcel.center_lat, home_parcel.center_lon,
                         wp.center_lat, wp.center_lon)
        w = work_attraction[idx] / (1.0 + d^2)
        total_weight += w
        cum_weights[i] = total_weight
    end

    # Weighted random selection
    if total_weight > 0.0
        r = rand(rng) * total_weight
        for (i, cw) in enumerate(cum_weights)
            if r <= cw
                return work_zones[indices[i]]
            end
        end
    end

    return work_zones[indices[end]]
end

"""
    place_businesses!(model, cfg, rng)

Place business agents in zones with SHOP or WORK fractions.
"""
function place_businesses!(model, cfg::SimConfig, rng)
    grid = model.zone_grid

    commercial_zones = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix
        if has_use(mix, SHOP) || has_use(mix, WORK)
            push!(commercial_zones, (r, c))
        end
    end

    mixed_zones = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if has_use(p.land_mix, RESIDENTIAL)
            if p.distance_to_center_km < 2.0
                push!(mixed_zones, (r, c))
            end
        end
    end

    all_biz_zones = vcat(commercial_zones, mixed_zones)
    isempty(all_biz_zones) && return

    sectors = [:retail, :office, :service, :industrial]

    for _ in 1:cfg.initial_businesses
        zone = all_biz_zones[rand(rng, 1:length(all_biz_zones))]
        sector = sectors[rand(rng, 1:length(sectors))]
        employees = rand(rng, 2:20)

        pos = random_position(model)

        add_agent!(pos, Business, model;
            sector = sector,
            employees = employees,
            revenue = 5000.0 * employees,
            zone = zone
        )

        grid.parcels[zone...].jobs += employees
    end
end

"""
    sample_weighted(rng, weights) -> Int

Sample an index from a probability vector. Simple O(n) implementation.
"""
function sample_weighted(rng, weights::Vector{Float64})
    r = rand(rng)
    cumsum = 0.0
    for i in eachindex(weights)
        cumsum += weights[i]
        if r <= cumsum
            return i
        end
    end
    return length(weights)
end
