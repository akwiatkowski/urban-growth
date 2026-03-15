"""
UrbanGrowth: Agent-based model of mixed urban/rural growth for Polish towns.
Simulates population movement, land development, and auto-optimizing bus routes
on real OSM road network data. Location configured via YAML files in `locations/`.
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
include("world/road_classifier.jl")
include("world/precompute.jl")
include("world/neighborhood.jl")
include("world/congestion.jl")
include("world/land_dynamics.jl")
include("world/settlement.jl")
include("world/construction.jl")
include("world/municipal_budget.jl")
include("world/gpu_grid.jl")

# Agent behaviors (depends on types + world)
include("agents/decisions.jl")
include("agents/resident.jl")
include("agents/lifecycle.jl")
include("agents/business.jl")

# Transport (depends on types + world + agents)
include("transport/commute.jl")
include("transport/walking_shed.jl")
include("transport/bus_heuristic.jl")
include("transport/bus_optimizer.jl")
include("transport/route_analysis.jl")
include("transport/transit_graph.jl")

# Simulation core (depends on everything above)
include("simulation/collectors.jl")
include("simulation/step_functions.jl")
include("simulation/model_init.jl")

# Public API
export SimConfig, ExternalCity, load_config, apply_overrides!, load_scenario
export LandUse, FARMLAND, RESIDENTIAL, SHOP, WORK, PARK, VACANT
export LandMix, LandParcel, ZoneGrid
export pure_mix, fraction, dominant_use, has_use
export Resident, Business
export BusStop, BusRoute, TransitSystem, daily_trips
export WalkingShedMap, compute_all_walking_sheds!
export TransitGraph, build_transit_graph, transit_travel_time, precompute_transit_matrix!
export PlaceLabel, GeoPolygon, GeoLine, PointFeature, MapFeatures
export download_map_features
export RoadSegment, parse_road_segments
# draw_roads! is in src/visualization/road_rendering.jl (requires Makie backend)
export build_segment_sharing, RibbonSegment, compute_ribbon_segments, ribbon_width_meters
export compute_stop_metrics, all_unique_stops
export expand_path_geometry
export collect_metrics!
export ConstructionEvent, find_construction_sites, execute_construction!
export detect_commercial_demand, execute_commercial_construction!
export compute_municipal_revenue, update_transit_budget!
export merge_similar_agents!, promote_young_agents!
export adjust_weights_for_preference!
export compute_cell_capacity, compute_settlement_weights, compute_eligible_cells
export initialize_capacities!, update_capacities!
export initialize_model, get_osm_bounds
export urban_agent_step!, urban_model_step!
export run_dashboard

end # module
