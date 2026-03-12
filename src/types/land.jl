"""
Land use types, parcels, and the zone grid that overlays the OSM area.
"""

@enum LandUse begin
    FARMLAND
    RESIDENTIAL
    COMMERCIAL
    INDUSTRIAL
    PARK
    VACANT
end

"""
    LandParcel

Represents one grid cell in the zone overlay. Tracks land use, population,
jobs, value, and development pressure for a ~200m x 200m area.
"""
mutable struct LandParcel
    land_use::LandUse
    population::Int
    jobs::Int
    land_value::Float64           # PLN/m²
    development_pressure::Float64 # 0-1
    transit_score::Float64        # 0-1, proximity to bus routes weighted by frequency
    center_lat::Float64           # geographic center of this cell
    center_lon::Float64
    nearest_node::Int             # nearest OSM graph node ID (0 if unset)
    building_count::Int           # number of OSM buildings in this cell
    building_area_m2::Float64     # total building footprint area in m²
end

LandParcel(lu::LandUse, lat::Float64, lon::Float64) = LandParcel(
    lu, 0, 0, 0.0, 0.0, 0.0, lat, lon, 0, 0, 0.0
)

"""
    ZoneGrid

Coarse grid overlaid on the OSM area. Each cell is a LandParcel.
`rows` and `cols` define the grid dimensions. `parcels` is stored row-major.
"""
struct ZoneGrid
    parcels::Matrix{LandParcel}
    rows::Int
    cols::Int
    min_lat::Float64
    max_lat::Float64
    min_lon::Float64
    max_lon::Float64
    cell_size_m::Float64
end

"""
    latlon_to_grid(grid, lat, lon) -> (row, col) or nothing

Convert geographic coordinates to grid indices. Returns nothing if outside bounds.
"""
function latlon_to_grid(grid::ZoneGrid, lat::Float64, lon::Float64)
    if lat < grid.min_lat || lat > grid.max_lat || lon < grid.min_lon || lon > grid.max_lon
        return nothing
    end
    # Fraction along each axis
    frac_row = (lat - grid.min_lat) / (grid.max_lat - grid.min_lat)
    frac_col = (lon - grid.min_lon) / (grid.max_lon - grid.min_lon)
    row = clamp(ceil(Int, frac_row * grid.rows), 1, grid.rows)
    col = clamp(ceil(Int, frac_col * grid.cols), 1, grid.cols)
    return (row, col)
end

"""
    grid_to_latlon(grid, row, col) -> (lat, lon)

Convert grid indices to the center geographic coordinates of that cell.
"""
function grid_to_latlon(grid::ZoneGrid, row::Int, col::Int)
    lat = grid.min_lat + (row - 0.5) / grid.rows * (grid.max_lat - grid.min_lat)
    lon = grid.min_lon + (col - 0.5) / grid.cols * (grid.max_lon - grid.min_lon)
    return (lat, lon)
end
