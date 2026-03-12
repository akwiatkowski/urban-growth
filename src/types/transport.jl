"""
Bus transit system types: stops, routes, and the overall transit system.
"""

"""
    BusStop

A stop on a bus route, located at an OSM graph node.
"""
struct BusStop
    node_id::Int           # OSM graph node
    lat::Float64
    lon::Float64
    name::String
end

"""
    BusRoute

A bus route connecting a sequence of stops along the road network.
"""
mutable struct BusRoute
    id::Int
    stops::Vector{BusStop}
    path_nodes::Vector{Int}   # Full path of OSM nodes between stops
    frequency::Float64        # Trips per day
    cost_per_trip::Float64    # PLN per trip (route length * cost factor)
    ridership::Float64        # Estimated daily riders
    active::Bool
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
end

TransitSystem() = TransitSystem(BusRoute[], 0.0, 0.0, 0.0)
