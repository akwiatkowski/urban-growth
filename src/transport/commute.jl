"""
Origin-Destination (OD) matrix computation from agent commute patterns.
Used as input for bus route optimization.

OD pairs are aggregated into "super-zones" (5x5 blocks of grid cells) to
concentrate demand enough to make bus routes viable even at low population.
"""

using SparseArrays

# Super-zone size: 20x20 grid cells = ~1km blocks at 50m resolution
const SUPER_ZONE_SIZE = 20

"""
    compute_od_matrix(model) -> (SparseMatrixCSC{Int, Int}, Int, Int)

Build an OD matrix aggregated to super-zones.
Returns (matrix, super_rows, super_cols).
Entry (i, j) = number of residents commuting from super-zone i to super-zone j.
"""
function compute_od_matrix(model)
    grid = model.zone_grid
    srows = cld(grid.rows, SUPER_ZONE_SIZE)  # ceiling division
    scols = cld(grid.cols, SUPER_ZONE_SIZE)
    n = srows * scols

    rows_idx = Int[]
    cols_idx = Int[]
    vals = Int[]

    for agent in allagents(model)
        agent isa Resident || continue
        hr, hc = agent.home_zone
        wr, wc = agent.work_zone

        # Map to super-zone
        s_hr = cld(hr, SUPER_ZONE_SIZE)
        s_hc = cld(hc, SUPER_ZONE_SIZE)
        s_wr = cld(wr, SUPER_ZONE_SIZE)
        s_wc = cld(wc, SUPER_ZONE_SIZE)

        origin = (s_hr - 1) * scols + s_hc
        dest = (s_wr - 1) * scols + s_wc

        push!(rows_idx, origin)
        push!(cols_idx, dest)
        push!(vals, round(Int, agent.weight))
    end

    if isempty(rows_idx)
        return spzeros(Int, n, n), srows, scols
    end

    return sparse(rows_idx, cols_idx, vals, n, n), srows, scols
end

"""
    top_od_pairs(od_matrix, k) -> Vector{Tuple{Int, Int, Int}}

Return the top-k OD pairs by volume as (origin_idx, dest_idx, volume).
"""
function top_od_pairs(od_matrix::SparseMatrixCSC, k::Int)
    pairs = Tuple{Int, Int, Int}[]
    rows_arr = rowvals(od_matrix)
    vals_arr = nonzeros(od_matrix)

    for col in 1:size(od_matrix, 2)
        for idx in nzrange(od_matrix, col)
            row = rows_arr[idx]
            val = vals_arr[idx]
            row == col && continue  # skip self-loops
            push!(pairs, (row, col, val))
        end
    end

    sort!(pairs, by = x -> -x[3])
    return pairs[1:min(k, length(pairs))]
end

"""
    superzone_idx_to_center(idx, scols, grid) -> (lat, lon)

Convert super-zone linear index to the geographic center of that super-zone.
"""
function superzone_idx_to_center(idx::Int, scols::Int, grid::ZoneGrid)
    sr = div(idx - 1, scols) + 1
    sc = mod(idx - 1, scols) + 1

    # Center grid cell of this super-zone
    center_r = min((sr - 1) * SUPER_ZONE_SIZE + cld(SUPER_ZONE_SIZE, 2), grid.rows)
    center_c = min((sc - 1) * SUPER_ZONE_SIZE + cld(SUPER_ZONE_SIZE, 2), grid.cols)

    p = grid.parcels[center_r, center_c]
    return (p.center_lat, p.center_lon)
end

"""
    zone_idx_to_rowcol(idx, cols) -> (row, col)

Convert linearized zone index back to (row, col).
"""
function zone_idx_to_rowcol(idx::Int, cols::Int)
    row = div(idx - 1, cols) + 1
    col = mod(idx - 1, cols) + 1
    return (row, col)
end
