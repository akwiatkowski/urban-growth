"""
Model initialization: creates the ABM with OSM space, zone grid, agents, and transit system.
"""

using Agents
using Random

"""
    initialize_model(; seed=42, cfg=nothing) -> AgentBasedModel

Build the complete simulation model:
1. Load OSM data → create OpenStreetMapSpace
2. Create zone grid overlay
3. Place initial resident and business agents on the road network
4. Initialize land values and transit system
"""
function initialize_model(; seed::Int=42, cfg::Union{SimConfig,Nothing}=nothing)
    rng = Random.MersenneTwister(seed)

    if cfg === nothing
        cfg = load_config()
    end

    # Download/load OSM data
    osm_path = download_osm_data(cfg)

    # Create the Agents.jl OpenStreetMap space
    space = OpenStreetMapSpace(osm_path)

    # Create ABM with both agent types
    # Agents.jl v7 requires agent_step!/model_step! as keyword args
    model = StandardABM(
        Union{Resident, Business}, space;
        agent_step! = urban_agent_step!,
        model_step! = urban_model_step!,
        rng = rng,
        warn = false,
        properties = Dict(
            :config => cfg,
            :zone_grid => nothing,    # set after creation
            :transit => TransitSystem(),
            :step_count => 0,
            :metrics_history => Dict{Symbol, Vector{Float64}}(
                :population => Float64[],
                :avg_commute => Float64[],
                :transit_ridership => Float64[],
                :sprawl_index => Float64[],
                :avg_satisfaction => Float64[],
                :commercial_zones => Float64[],
                :residential_zones => Float64[],
                :bus_routes_active => Float64[],
            ),
        )
    )

    # Load OSM graph for zone grid node assignment
    osm_graph = load_osm_graph(osm_path)

    # Create zone grid (building data loaded inside if use_osm_buildings)
    grid = create_zone_grid(cfg, osm_graph)
    model.zone_grid = grid

    # When using buildings: override agent counts from building-derived population
    if cfg.use_osm_buildings
        total_pop = sum(grid.parcels[r, c].population for r in 1:grid.rows, c in 1:grid.cols)
        total_jobs = sum(grid.parcels[r, c].jobs for r in 1:grid.rows, c in 1:grid.cols)

        # Cap agents to keep simulation tractable: 1 agent per ~10 real people
        # (agent represents a household/firm, not an individual)
        agent_scale = 10
        cfg.initial_residents = max(50, total_pop ÷ agent_scale)
        cfg.initial_businesses = max(10, total_jobs ÷ (agent_scale * 10))

        @info "Agent counts from buildings" total_pop total_jobs residents=cfg.initial_residents businesses=cfg.initial_businesses
    end

    # Initialize land values
    update_land_values!(grid, cfg)

    # Place resident agents
    place_residents!(model, cfg, rng)

    # Place business agents
    place_businesses!(model, cfg, rng)

    @info "Model initialized" residents=cfg.initial_residents businesses=cfg.initial_businesses grid_size=(grid.rows, grid.cols)

    return model
end

"""
    place_residents!(model, cfg, rng)

Place initial residents on the road network, distributed according to
the initial land use pattern (more residents near the town center).
Uses `has_use` to find cells with residential fraction above threshold.
"""
function place_residents!(model, cfg::SimConfig, rng)
    grid = model.zone_grid

    # Collect zones with residential use (fractional, threshold 5%)
    residential_zones = Tuple{Int,Int}[]
    weights = Float64[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if has_use(p.land_mix, RESIDENTIAL) || has_use(p.land_mix, SHOP)
            push!(residential_zones, (r, c))
            if cfg.use_osm_buildings && p.population > 0
                # Weight by building-derived population (realistic density)
                push!(weights, Float64(p.population))
            else
                d = haversine_km(p.center_lat, p.center_lon, cfg.center_lat, cfg.center_lon)
                push!(weights, 1.0 / (1.0 + d))
            end
        end
    end

    if isempty(residential_zones)
        @warn "No residential zones found, placing agents randomly"
        for _ in 1:cfg.initial_residents
            pos = random_position(model)
            add_agent!(pos, Resident, model;
                income = 3000.0 + 4000.0 * rand(rng),
                home_zone = (1, 1),
                work_zone = (1, 1),
                satisfaction = 0.5,
                commute_mode = :car,
                commute_time = 30.0,
                years_at_location = rand(rng, 0:10)
            )
        end
        return
    end

    # Normalize weights
    total_w = sum(weights)
    weights ./= total_w

    # Collect work zones: cells with SHOP, WORK, or RESIDENTIAL fraction
    work_zones = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix
        if has_use(mix, SHOP) || has_use(mix, WORK) || has_use(mix, RESIDENTIAL)
            push!(work_zones, (r, c))
        end
    end
    isempty(work_zones) && (work_zones = residential_zones)

    for _ in 1:cfg.initial_residents
        # Pick home zone weighted by centrality
        zone_idx = sample_weighted(rng, weights)
        home = residential_zones[zone_idx]

        # Pick work zone (biased toward commercial/center)
        work = work_zones[rand(rng, 1:length(work_zones))]

        # Income: log-normal-ish distribution, mean ~5000 PLN
        income = 2500.0 + 5000.0 * rand(rng)

        # Place on road near home zone
        pos = random_position(model)

        agent = add_agent!(pos, Resident, model;
            income = income,
            home_zone = home,
            work_zone = work,
            satisfaction = 0.5,
            commute_mode = rand(rng) < 0.8 ? :car : :bus,
            commute_time = 30.0,
            years_at_location = rand(rng, 0:10)
        )

        # Update zone population
        grid.parcels[home...].population += 1
    end
end

"""
    place_businesses!(model, cfg, rng)

Place business agents in zones with SHOP or WORK fractions.
"""
function place_businesses!(model, cfg::SimConfig, rng)
    grid = model.zone_grid

    # Zones with SHOP or WORK presence
    commercial_zones = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix
        if has_use(mix, SHOP) || has_use(mix, WORK)
            push!(commercial_zones, (r, c))
        end
    end

    # Also allow businesses in residential zones near center
    mixed_zones = Tuple{Int,Int}[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if has_use(p.land_mix, RESIDENTIAL)
            d = haversine_km(p.center_lat, p.center_lon, cfg.center_lat, cfg.center_lon)
            if d < 2.0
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
