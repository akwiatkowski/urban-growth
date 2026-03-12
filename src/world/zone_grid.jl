"""
Create and manage the zone grid overlay on the OSM area.
Each cell is ~200m and tracks land use, population, and economic state.
"""

"""
    create_zone_grid(cfg::SimConfig, osm_graph) -> ZoneGrid

Create a grid of LandParcels covering the simulation area.

When `cfg.use_osm_buildings` is true, land use, population, and jobs are
derived from real OSM building footprints. Otherwise falls back to the
distance-from-center heuristic.
"""
function create_zone_grid(cfg::SimConfig, osm_graph)
    min_lat, max_lat, min_lon, max_lon = get_osm_bounds(cfg)

    # Grid dimensions from area size and cell size
    # Area in meters: 1° latitude ≈ 111,320 m (meridional arc length)
    lat_span_m = (max_lat - min_lat) * 111_320.0
    lon_span_m = (max_lon - min_lon) * 111_320.0 * cosd(cfg.center_lat)

    rows = max(10, round(Int, lat_span_m / cfg.grid_cell_size_m))
    cols = max(10, round(Int, lon_span_m / cfg.grid_cell_size_m))

    @info "Creating zone grid" rows cols cell_size_m=cfg.grid_cell_size_m

    parcels = Matrix{LandParcel}(undef, rows, cols)

    for r in 1:rows, c in 1:cols
        lat = min_lat + (r - 0.5) / rows * (max_lat - min_lat)
        lon = min_lon + (c - 0.5) / cols * (max_lon - min_lon)
        parcels[r, c] = LandParcel(FARMLAND, lat, lon)
    end

    grid = ZoneGrid(parcels, rows, cols, min_lat, max_lat, min_lon, max_lon, cfg.grid_cell_size_m)

    if cfg.use_osm_buildings
        # Real building data path
        buildings = download_building_data(cfg)
        stats = compute_cell_building_stats(buildings, grid)
        assign_land_use_from_buildings!(grid, stats, cfg)
        populate_from_buildings!(grid, stats)
    else
        # Fallback: distance-based heuristic
        assign_land_use_by_distance!(grid, cfg)
    end

    # Map each parcel to its nearest OSM graph node
    assign_nearest_nodes!(grid, osm_graph)

    return grid
end

"""
    assign_land_use_by_distance!(grid, cfg)

Fallback heuristic: assign land use based on distance from town center.
- < 0.5 km: 60% RESIDENTIAL, 40% COMMERCIAL (town center)
- 0.5–1.5 km: 60% RES, 15% COM, 25% FARM (inner ring)
- 1.5–3 km: 30% RES, 70% FARM (suburban ring)
- > 3 km: 5% RES, 95% FARM (rural)
"""
function assign_land_use_by_distance!(grid::ZoneGrid, cfg::SimConfig)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        d_km = haversine_km(parcel.center_lat, parcel.center_lon,
                            cfg.center_lat, cfg.center_lon)

        parcel.land_use = if d_km < 0.5
            rand() < 0.4 ? COMMERCIAL : RESIDENTIAL
        elseif d_km < 1.5
            p = rand()
            p < 0.6 ? RESIDENTIAL : (p < 0.75 ? COMMERCIAL : FARMLAND)
        elseif d_km < 3.0
            rand() < 0.3 ? RESIDENTIAL : FARMLAND
        else
            rand() < 0.05 ? RESIDENTIAL : FARMLAND
        end
    end
end

"""
    haversine_km(lat1, lon1, lat2, lon2) -> Float64

Great-circle distance between two points in kilometers.
Uses the Haversine formula.
- R_earth ≈ 6371 km (mean radius, IUGG)
"""
function haversine_km(lat1::Float64, lon1::Float64, lat2::Float64, lon2::Float64)
    R = 6371.0  # km, mean Earth radius (IUGG)
    dlat = deg2rad(lat2 - lat1)
    dlon = deg2rad(lon2 - lon1)
    a = sin(dlat/2)^2 + cosd(lat1) * cosd(lat2) * sin(dlon/2)^2
    return 2R * asin(sqrt(a))
end

"""
    assign_nearest_nodes!(grid, osm_graph)

For each parcel, find the nearest node in the OSM road graph.
Uses brute-force search over graph nodes (grid is small enough).
"""
function assign_nearest_nodes!(grid::ZoneGrid, osm_graph)
    # Get all node locations from the OSM graph
    # LightOSM stores node coordinates in the graph's node metadata
    node_ids = collect(keys(osm_graph.nodes))

    node_lats = Float64[]
    node_lons = Float64[]
    for nid in node_ids
        node = osm_graph.nodes[nid]
        push!(node_lats, node.location.lat)
        push!(node_lons, node.location.lon)
    end

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        best_dist = Inf
        best_idx = 1
        for i in eachindex(node_ids)
            d = haversine_km(parcel.center_lat, parcel.center_lon, node_lats[i], node_lons[i])
            if d < best_dist
                best_dist = d
                best_idx = i
            end
        end
        parcel.nearest_node = node_ids[best_idx]
    end
end
