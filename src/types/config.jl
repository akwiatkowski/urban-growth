"""
Simulation configuration. Reads coordinates from .env file.
"""

using DotEnv

"""
    SimConfig

Global simulation parameters. Center coordinates and area size come from .env
so they're not committed to version control.
"""
Base.@kwdef mutable struct SimConfig
    # Map center (from .env)
    center_lat::Float64 = 52.4747
    center_lon::Float64 = 17.2872
    area_size_km::Float64 = 10.0

    # Time
    steps_per_year::Int = 4          # 1 step = 1 quarter
    total_steps::Int = 80            # 20 years

    # Grid
    grid_cell_size_m::Float64 = 50.0   # meters per grid cell (50m → ~200×200 grid)

    # OSM Buildings
    use_osm_buildings::Bool = true      # use real OSM building data for land use + population

    # Population
    initial_residents::Int = 300
    initial_businesses::Int = 50

    # Economics (land value model)
    # V = V_base * (1 + k_center/(1+d_center)) * (1 + α_transit*transit) * (1 + α_pop*pop)
    v_base::Float64 = 5.0             # PLN/m², rural baseline near Pobiedziska
    k_center::Float64 = 9.0           # centrality premium (town center ~10x rural)
    alpha_transit::Float64 = 0.20     # transit premium — Debrezion et al. (2007), DOI:10.1007/s11146-007-9032-z
    alpha_pop::Float64 = 0.10         # agglomeration factor — Combes et al. (2012), Econometrica 80(5)

    # Development pressure thresholds
    dev_threshold::Float64 = 0.6      # pressure above which land transitions
    w_pop::Float64 = 0.3              # weight: nearby population
    w_road::Float64 = 0.2             # weight: road access
    w_value::Float64 = 0.3            # weight: value/build cost ratio
    w_zone::Float64 = 0.2             # weight: zone penalty
    build_cost::Float64 = 3000.0      # PLN/m² construction cost

    # Resident satisfaction weights (sum to 1.0)
    w_commute::Float64 = 0.35
    w_rent::Float64 = 0.30
    w_green::Float64 = 0.15
    w_service::Float64 = 0.20
    satisfaction_threshold::Float64 = 0.3
    relocation_rate::Float64 = 0.10   # max fraction relocating per step

    # Transport
    bus_reoptimize_interval::Int = 4  # re-optimize routes every 4 steps (annually)
    bus_stop_spacing_m::Float64 = 500.0
    bus_budget::Float64 = 100000.0    # annual transit budget (PLN)
    bus_f_min::Float64 = 2.0          # min frequency (trips/day) if route active
    bus_f_max::Float64 = 20.0         # max frequency (trips/day)
    bus_cost_per_trip_km::Float64 = 15.0  # PLN per trip-km
    max_candidate_routes::Int = 15
end

"""
    load_config(env_path=".env") -> SimConfig

Load config, overriding center coordinates from .env if the file exists.
"""
function load_config(env_path::String=joinpath(@__DIR__, "..", "..", ".env"))
    cfg = SimConfig()
    if isfile(env_path)
        env = DotEnv.config(env_path)
        haskey(env, "CENTER_LAT") && (cfg.center_lat = parse(Float64, env["CENTER_LAT"]))
        haskey(env, "CENTER_LON") && (cfg.center_lon = parse(Float64, env["CENTER_LON"]))
        haskey(env, "AREA_SIZE_KM") && (cfg.area_size_km = parse(Float64, env["AREA_SIZE_KM"]))
    end
    return cfg
end
