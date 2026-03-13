"""
UrbanGrowth: Agent-based model of mixed urban/rural growth for Polish towns.
Simulates population movement, land development, and auto-optimizing bus routes
on real OSM road network data. Location configured via YAML files in `config/`.
"""
module UrbanGrowth

using Agents
using LightOSM
using Graphs
using Random
using Statistics
using LinearAlgebra
using SparseArrays
using Metal
using KernelAbstractions

# Types (loaded first, no internal deps)
include("types/config.jl")
include("types/land.jl")
include("types/agents.jl")
include("types/transport.jl")
include("types/map_features.jl")

# World building (depends on types)
include("world/osm_loader.jl")
include("world/building_loader.jl")
include("world/osm_poi_loader.jl")
include("world/feature_loader.jl")
include("world/zone_grid.jl")
include("world/spatial_index.jl")
include("world/economics.jl")
include("world/land_dynamics.jl")
include("world/gpu_grid.jl")

# Agent behaviors (depends on types + world)
include("agents/decisions.jl")
include("agents/resident.jl")
include("agents/business.jl")

# Transport (depends on types + world + agents)
include("transport/commute.jl")
include("transport/bus_heuristic.jl")
include("transport/bus_optimizer.jl")
include("transport/route_analysis.jl")

# Simulation core (depends on everything above)
include("simulation/collectors.jl")
include("simulation/step_functions.jl")
include("simulation/model_init.jl")

# Public API
export SimConfig, ExternalCity, load_config
export LandUse, FARMLAND, RESIDENTIAL, SHOP, WORK, PARK, VACANT
export LandMix, LandParcel, ZoneGrid
export pure_mix, fraction, dominant_use, has_use
export Resident, Business
export BusStop, BusRoute, TransitSystem
export PlaceLabel, GeoPolygon, GeoLine, PointFeature, MapFeatures
export download_map_features
export build_segment_sharing, compute_offset_routes, compute_stop_metrics, all_unique_stops
export collect_metrics!
export initialize_model, get_osm_bounds
export urban_agent_step!, urban_model_step!
export run_dashboard

end # module
