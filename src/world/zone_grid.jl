"""
Create and manage the zone grid overlay on the OSM area.
Each cell is ~50m and tracks mixed land use, population, and economic state.
"""

using NearestNeighbors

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

    # Enrich grid with POI data (parks, amenities, shops)
    pois = download_poi_data(cfg)
    integrate_pois_into_grid!(grid, pois)

    # Map each parcel to its nearest OSM graph node via KDTree
    assign_nearest_nodes!(grid, osm_graph)

    return grid
end

"""
    assign_land_use_by_distance!(grid, cfg)

Fallback heuristic: assign land use based on distance from town center.
- < 0.5 km: 60% RESIDENTIAL, 40% SHOP (town center)
- 0.5–1.5 km: 60% RES, 15% SHOP, 25% FARM (inner ring)
- 1.5–3 km: 30% RES, 70% FARM (suburban ring)
- > 3 km: 5% RES, 95% FARM (rural)
"""
function assign_land_use_by_distance!(grid::ZoneGrid, cfg::SimConfig)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        d_km = haversine_km(parcel.center_lat, parcel.center_lon,
                            cfg.center_lat, cfg.center_lon)

        parcel.land_mix = if d_km < 0.5
            rand() < 0.4 ? pure_mix(SHOP) : pure_mix(RESIDENTIAL)
        elseif d_km < 1.5
            p = rand()
            p < 0.6 ? pure_mix(RESIDENTIAL) : (p < 0.75 ? pure_mix(SHOP) : pure_mix(FARMLAND))
        elseif d_km < 3.0
            rand() < 0.3 ? pure_mix(RESIDENTIAL) : pure_mix(FARMLAND)
        else
            rand() < 0.05 ? pure_mix(RESIDENTIAL) : pure_mix(FARMLAND)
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

For each parcel, find the nearest node in the OSM road graph using a KDTree.

Uses equirectangular projection to convert lat/lon to meters, then builds
a KDTree from NearestNeighbors.jl for O(N log M) lookups (N=grid cells,
M=graph nodes) instead of brute-force O(N×M).
"""
function assign_nearest_nodes!(grid::ZoneGrid, osm_graph)
    # Collect all node IDs and their projected coordinates
    node_ids = collect(keys(osm_graph.nodes))
    n_nodes = length(node_ids)
    n_nodes == 0 && return

    # Equirectangular projection centered on grid midpoint
    # At latitude φ, 1° lat ≈ 111,320 m, 1° lon ≈ 111,320·cos(φ) m
    mid_lat = (grid.min_lat + grid.max_lat) / 2.0
    m_per_deg_lat = 111_320.0
    m_per_deg_lon = 111_320.0 * cosd(mid_lat)

    # Build node coordinate matrix (2 × n_nodes) for KDTree
    node_coords = Matrix{Float64}(undef, 2, n_nodes)
    for (i, nid) in enumerate(node_ids)
        node = osm_graph.nodes[nid]
        node_coords[1, i] = node.location.lat * m_per_deg_lat
        node_coords[2, i] = node.location.lon * m_per_deg_lon
    end

    tree = KDTree(node_coords)

    # Query each parcel's nearest node
    query = Vector{Float64}(undef, 2)
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        query[1] = parcel.center_lat * m_per_deg_lat
        query[2] = parcel.center_lon * m_per_deg_lon
        idxs, _ = knn(tree, query, 1)
        parcel.nearest_node = node_ids[idxs[1]]
    end
end
