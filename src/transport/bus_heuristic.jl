"""
Greedy heuristic for generating candidate bus routes from OD patterns.
These candidates are then fed to the JuMP MILP optimizer for selection.
"""

"""
    generate_candidate_routes(model) -> Vector{BusRoute}

Generate candidate bus routes by:
1. Computing the super-zone OD matrix from commuter patterns
2. Selecting top OD pairs by volume
3. Creating routes along straight-line paths between super-zone centers
4. Placing stops every ~500m
"""
function generate_candidate_routes(model)
    cfg = model.config
    grid = model.zone_grid

    od, srows, scols = compute_od_matrix(model)
    top_pairs = top_od_pairs(od, cfg.max_candidate_routes * 2)

    isempty(top_pairs) && return BusRoute[]

    candidates = BusRoute[]

    for (i, (origin_idx, dest_idx, volume)) in enumerate(top_pairs)
        i > cfg.max_candidate_routes && break
        volume < 1 && continue

        o_lat, o_lon = superzone_idx_to_center(origin_idx, scols, grid)
        d_lat, d_lon = superzone_idx_to_center(dest_idx, scols, grid)

        # Route distance
        d_km = haversine_km(o_lat, o_lon, d_lat, d_lon)
        d_km < 0.5 && continue  # too short for a bus route

        # Generate stops along the route (linear interpolation)
        n_stops = max(2, round(Int, d_km * 1000.0 / cfg.bus_stop_spacing_m))
        stops = BusStop[]

        for s in 0:(n_stops-1)
            frac = s / max(1, n_stops - 1)
            lat = o_lat + frac * (d_lat - o_lat)
            lon = o_lon + frac * (d_lon - o_lon)

            # Find nearest OSM node
            gc = latlon_to_grid(grid, lat, lon)
            node_id = if gc !== nothing
                grid.parcels[gc...].nearest_node
            else
                0
            end

            push!(stops, BusStop(node_id, lat, lon, "R$(length(candidates)+1)-S$s"))
        end

        cost = d_km * cfg.bus_cost_per_trip_km

        route = BusRoute(
            length(candidates) + 1,
            stops,
            Int[],
            cfg.bus_f_min,
            cost,
            Float64(volume),
            false
        )
        push!(candidates, route)
    end

    @info "Generated candidate bus routes" count=length(candidates)
    return candidates
end
