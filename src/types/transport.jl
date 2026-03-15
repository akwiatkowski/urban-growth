"""
Bus transit system types: stops, routes, and the overall transit system.
"""

"""
    BusStop

A stop on a bus route, located at an OSM graph node.
"""
mutable struct BusStop
    node_id::Int           # OSM graph node
    lat::Float64
    lon::Float64
    name::String
    daily_boardings::Float64    # accumulated per step, reset after snapshot
    daily_alightings::Float64   # accumulated per step, reset after snapshot
    # Snapshot fields: copy of daily counters taken before reset, so export
    # (which runs after the step completes) reads correct values.
    export_boardings::Float64
    export_alightings::Float64
end

# Convenience constructors — snapshot fields default to 0.0
BusStop(node_id::Int, lat::Float64, lon::Float64, name::String) =
    BusStop(node_id, lat, lon, name, 0.0, 0.0, 0.0, 0.0)
BusStop(node_id::Int, lat::Float64, lon::Float64, name::String,
        boardings::Float64, alightings::Float64) =
    BusStop(node_id, lat, lon, name, boardings, alightings, 0.0, 0.0)

"""
    BusRoute

A bus route connecting a sequence of stops along the road network.
`name` is a human-readable route name derived from notable stops
(e.g. "Centrum → Szkoła → Stacja PKP").
"""
mutable struct BusRoute
    id::Int
    name::String              # Human-readable route name from notable stops
    stops::Vector{BusStop}
    path_nodes::Vector{Int}   # Full path of OSM nodes between stops
    frequency::Float64        # Trips per day (total = peak_frequency*peak_hours + offpeak_frequency*offpeak_hours)
    cost_per_trip::Float64    # PLN per trip (route length * cost factor)
    ridership::Float64        # Estimated daily riders
    active::Bool
    route_type::Symbol        # :loop, :feeder, :radial, or :corridor
    peak_frequency::Float64   # Trips per hour during peak (commute hours)
    offpeak_frequency::Float64 # Trips per hour during off-peak
    observed_ridership::Float64  # Sum of boardings+alightings from previous step (Phase 14B)
    # ── Stop modification memory ─────────────────────────────────────────
    # Previous stop configuration stored before mutation, so changes can be
    # reverted if observed ridership drops after the modification.
    prev_stops::Vector{BusStop}              # stops before last mutation (empty = no pending evaluation)
    prev_path_nodes::Vector{Int}             # path_nodes before last mutation
    prev_observed_ridership::Float64         # ridership before last mutation
end

# Full constructor (all fields)
function BusRoute(id, name, stops, path_nodes, frequency, cost_per_trip,
                  ridership, active, route_type, peak_frequency,
                  offpeak_frequency, observed_ridership)
    BusRoute(id, name, stops, path_nodes, frequency, cost_per_trip,
             ridership, active, route_type, peak_frequency,
             offpeak_frequency, observed_ridership,
             BusStop[], Int[], 0.0)  # empty memory
end

"""
    StopModification

Records a recent stop change for visualization in animation frames.
Modifications fade after `fade_steps` simulation steps.
"""
struct StopModification
    lat::Float64
    lon::Float64
    mod_type::Symbol   # :added, :moved_from, :moved_to, :removed
    step::Int          # simulation step when this happened
    route_name::String
end

"""
    TransitSystem

Holds all bus routes and global transit metrics.
"""
mutable struct TransitSystem
    routes::Vector{BusRoute}
    total_ridership::Float64
    total_cost::Float64
    coverage_fraction::Float64   # Fraction of populated zones within walk distance of a stop
    optimization_count::Int      # How many times optimize_routes! has run
    last_modified_route_idx::Int # Index of route modified (0 = none pending)
    last_modified_cycle::Int     # Cycle when modification was made (evaluate after 2 cycles)
    prev_system_ridership::Float64  # Total system observed ridership before last modification
    recent_modifications::Vector{StopModification}  # Recent stop changes for animation overlay
    next_corridor_id::Int        # Monotonic counter for unique corridor route IDs
end

TransitSystem() = TransitSystem(BusRoute[], 0.0, 0.0, 0.0, 0, 0, 0, 0.0, StopModification[], 0)

"""
    daily_trips(route::BusRoute, cfg) -> Float64

Total daily trips from peak and off-peak frequencies.
daily_trips = peak_frequency × peak_hours + offpeak_frequency × offpeak_hours

Falls back to `route.frequency` if peak/offpeak are zero (backwards compatibility).
"""
function daily_trips(route::BusRoute, cfg)
    fp = route.peak_frequency
    fo = route.offpeak_frequency
    if fp > 0.0 || fo > 0.0
        return fp * cfg.peak_hours + fo * cfg.offpeak_hours
    end
    return route.frequency
end

"""
    route_distance_km(route::BusRoute, osm_graph) -> Float64

Compute total route distance in km by summing edge weights along path_nodes.
Edge weights from LightOSM (weight_type=:distance, graph_type=:light) are in km.
Falls back to haversine sum between stops if path_nodes is empty.
"""
function route_distance_km(route::BusRoute, osm_graph)
    if !isempty(route.path_nodes) && length(route.path_nodes) >= 2
        total_km = 0.0
        for i in 1:(length(route.path_nodes) - 1)
            nid_a = route.path_nodes[i]
            nid_b = route.path_nodes[i + 1]
            idx_a = get(osm_graph.node_to_index, nid_a, nothing)
            idx_b = get(osm_graph.node_to_index, nid_b, nothing)
            if idx_a !== nothing && idx_b !== nothing
                w = osm_graph.weights[idx_a, idx_b]
                if w > 0.0 && !isinf(w)
                    total_km += w
                end
            end
        end
        return total_km
    end

    # Fallback: sum haversine distances between consecutive stops
    isempty(route.stops) && return 0.0
    total = 0.0
    for i in 1:(length(route.stops) - 1)
        s1, s2 = route.stops[i], route.stops[i + 1]
        # haversine_km may not be available here yet, use inline formula
        dlat = deg2rad(s2.lat - s1.lat)
        dlon = deg2rad(s2.lon - s1.lon)
        a = sin(dlat/2)^2 + cosd(s1.lat) * cosd(s2.lat) * sin(dlon/2)^2
        total += 2 * 6371.0 * asin(sqrt(a))
    end
    return total
end
