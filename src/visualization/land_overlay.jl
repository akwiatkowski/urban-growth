"""
Color-coded land use overlay on the map.
Each grid cell is drawn as a semi-transparent rectangle.
"""

using GLMakie
using UrbanGrowth

# Color scheme for land use types
const LAND_USE_COLORS = Dict(
    FARMLAND    => RGBAf(0.4, 0.7, 0.2, 0.3),   # green
    RESIDENTIAL => RGBAf(0.9, 0.8, 0.3, 0.35),   # yellow
    SHOP        => RGBAf(0.9, 0.3, 0.3, 0.4),    # red (was COMMERCIAL)
    WORK        => RGBAf(0.6, 0.4, 0.7, 0.35),   # purple (was INDUSTRIAL)
    PARK        => RGBAf(0.2, 0.8, 0.4, 0.3),    # bright green
    VACANT      => RGBAf(0.7, 0.7, 0.7, 0.2),    # gray
)

"""
    setup_land_overlay!(ax, model) -> Observable

Create the land use overlay polygons on the map axis.
Returns an Observable of the color matrix for updates.
"""
function setup_land_overlay!(ax, model)
    grid = model.zone_grid

    # Create observable arrays for the heatmap
    colors_obs = Observable(compute_land_colors(grid))

    # Draw as a heatmap over the geographic extent
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)

    heatmap!(ax, lons, lats, colors_obs;
        colormap = :viridis,
        colorrange = (0, 5),
        alpha = 0.35,
    )

    return colors_obs
end

"""
    compute_land_colors(grid) -> Matrix{Float64}

Convert dominant land use to numeric values for the heatmap colormap.
"""
function compute_land_colors(grid::ZoneGrid)
    colors = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        lu = dominant_use(grid.parcels[r, c])
        colors[c, r] = if lu == FARMLAND
            0.0
        elseif lu == RESIDENTIAL
            1.0
        elseif lu == SHOP
            2.0
        elseif lu == WORK
            3.0
        elseif lu == PARK
            4.0
        else  # VACANT
            5.0
        end
    end
    return colors
end

"""
    update_land_overlay!(colors_obs, grid)

Update the land use color overlay with current grid state.
"""
function update_land_overlay!(colors_obs, grid::ZoneGrid)
    colors_obs[] = compute_land_colors(grid)
end
