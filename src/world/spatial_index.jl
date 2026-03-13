"""
Spatial index infrastructure using KDTrees for fast proximity queries.

Provides O(log N) lookups for:
- Grid cells within a radius of a point
- Nearest OSM nodes to a point

Built once at model init, reused by transit scoring, stop placement,
satisfaction computation, and mode choice.
"""

using NearestNeighbors

"""
    SpatialIndex

KDTree-based spatial index for the simulation grid and OSM nodes.

All coordinates are stored in equirectangular-projected meters for
accurate distance queries (at Pobiedziska's latitude, this projection
has < 0.1% error over the 10 km simulation area).
"""
struct SpatialIndex
    # Grid cell KDTree (2 × N_cells), projected meters
    cell_tree::KDTree
    cell_coords::Matrix{Float64}     # 2 × (rows*cols), same order as linear indexing

    # Drive graph node KDTree
    drive_node_tree::KDTree
    drive_node_ids::Vector{Int}      # OSM node IDs in same order as tree points

    # Walk graph node KDTree (includes footpaths, pedestrian streets)
    walk_node_tree::KDTree
    walk_node_ids::Vector{Int}       # OSM node IDs in same order as tree points

    # Projection parameters
    m_per_deg_lat::Float64
    m_per_deg_lon::Float64
end

"""
    build_spatial_index(grid::ZoneGrid, osm_graph_drive; osm_graph_walk=nothing) -> SpatialIndex

Build KDTrees for grid cells, drive graph nodes, and walk graph nodes.

Grid cells are indexed in linear order (row-major, matching Julia's
`LinearIndices` for the parcels matrix).

The walk graph KDTree enables `nearest_walk_node` lookups for walking shed
computation. If `osm_graph_walk` is not provided, the drive graph nodes
are used as a fallback (walking sheds will be less accurate but functional).
"""
function build_spatial_index(grid::ZoneGrid, osm_graph_drive; osm_graph_walk=nothing)
    mid_lat = (grid.min_lat + grid.max_lat) / 2.0
    m_per_deg_lat = 111_320.0
    m_per_deg_lon = 111_320.0 * cosd(mid_lat)

    # ── Grid cell KDTree ─────────────────────────────────────────────────
    n_cells = grid.rows * grid.cols
    cell_coords = Matrix{Float64}(undef, 2, n_cells)
    idx = 0
    for c in 1:grid.cols, r in 1:grid.rows
        # Linear indexing in Julia is column-major: (r,c) → r + (c-1)*rows
        # But we iterate to match LinearIndices(parcels)
        idx += 1
        p = grid.parcels[r, c]
        cell_coords[1, idx] = p.center_lat * m_per_deg_lat
        cell_coords[2, idx] = p.center_lon * m_per_deg_lon
    end

    # Wait — Julia's Matrix linear indexing is column-major: parcels[1,1], parcels[2,1], ...
    # Let's use the same order as LinearIndices(grid.parcels)
    cell_coords2 = Matrix{Float64}(undef, 2, n_cells)
    lin = LinearIndices(grid.parcels)
    for r in 1:grid.rows, c in 1:grid.cols
        li = lin[r, c]
        p = grid.parcels[r, c]
        cell_coords2[1, li] = p.center_lat * m_per_deg_lat
        cell_coords2[2, li] = p.center_lon * m_per_deg_lon
    end

    cell_tree = KDTree(cell_coords2)

    # ── Drive node KDTree ────────────────────────────────────────────────
    drive_node_ids = collect(keys(osm_graph_drive.nodes))
    n_nodes = length(drive_node_ids)
    drive_coords = Matrix{Float64}(undef, 2, n_nodes)
    for (i, nid) in enumerate(drive_node_ids)
        node = osm_graph_drive.nodes[nid]
        drive_coords[1, i] = node.location.lat * m_per_deg_lat
        drive_coords[2, i] = node.location.lon * m_per_deg_lon
    end
    drive_node_tree = KDTree(drive_coords)

    # ── Walk node KDTree ────────────────────────────────────────────────
    walk_source = osm_graph_walk !== nothing ? osm_graph_walk : osm_graph_drive
    walk_node_ids = collect(keys(walk_source.nodes))
    n_walk = length(walk_node_ids)
    walk_coords = Matrix{Float64}(undef, 2, n_walk)
    for (i, nid) in enumerate(walk_node_ids)
        node = walk_source.nodes[nid]
        walk_coords[1, i] = node.location.lat * m_per_deg_lat
        walk_coords[2, i] = node.location.lon * m_per_deg_lon
    end
    walk_node_tree = KDTree(walk_coords)

    @info "Spatial index built" cells=n_cells drive_nodes=n_nodes walk_nodes=n_walk

    return SpatialIndex(cell_tree, cell_coords2, drive_node_tree, drive_node_ids,
                        walk_node_tree, walk_node_ids,
                        m_per_deg_lat, m_per_deg_lon)
end

"""
    cells_within_radius(idx::SpatialIndex, lat, lon, radius_m) -> Vector{Int}

Find all grid cell linear indices within `radius_m` meters of (lat, lon).
Returns linear indices into `grid.parcels`.
"""
function cells_within_radius(idx::SpatialIndex, lat::Float64, lon::Float64, radius_m::Float64)
    query = [lat * idx.m_per_deg_lat, lon * idx.m_per_deg_lon]
    return inrange(idx.cell_tree, query, radius_m)
end

"""
    nearest_cell(idx::SpatialIndex, lat, lon) -> Int

Find the nearest grid cell linear index to (lat, lon).
"""
function nearest_cell(idx::SpatialIndex, lat::Float64, lon::Float64)
    query = [lat * idx.m_per_deg_lat, lon * idx.m_per_deg_lon]
    idxs, _ = knn(idx.cell_tree, query, 1)
    return idxs[1]
end

"""
    nearest_drive_node(idx::SpatialIndex, lat, lon) -> Int

Find the nearest drive graph OSM node ID to (lat, lon).
"""
function nearest_drive_node(idx::SpatialIndex, lat::Float64, lon::Float64)
    query = [lat * idx.m_per_deg_lat, lon * idx.m_per_deg_lon]
    idxs, _ = knn(idx.drive_node_tree, query, 1)
    return idx.drive_node_ids[idxs[1]]
end

"""
    nearest_walk_node(idx::SpatialIndex, lat, lon) -> Union{Int, Nothing}

Find the nearest walk graph OSM node ID to (lat, lon).
Returns nothing if the walk node tree is empty.
"""
function nearest_walk_node(idx::SpatialIndex, lat::Float64, lon::Float64)
    isempty(idx.walk_node_ids) && return nothing
    query = [lat * idx.m_per_deg_lat, lon * idx.m_per_deg_lon]
    idxs, _ = knn(idx.walk_node_tree, query, 1)
    return idx.walk_node_ids[idxs[1]]
end
