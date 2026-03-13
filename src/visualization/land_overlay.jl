"""
Color-coded land use overlay on the map using RGBA blending.

Each grid cell's color is a weighted blend of land use colors
based on the LandMix fractions — mixed-use cells show blended colors.
Uses `image!` for direct RGBA matrix rendering.
"""

# No explicit Makie backend import — this file is included by scripts that load
# either GLMakie (dashboard) or CairoMakie (export). Both re-export Makie types.
using UrbanGrowth

# Base colors for each land use type (full opacity — blending handles alpha)
const LAND_USE_COLORS = Dict(
    FARMLAND    => RGBAf(0.4, 0.7, 0.2, 1.0),   # green
    RESIDENTIAL => RGBAf(0.9, 0.8, 0.3, 1.0),   # yellow
    SHOP        => RGBAf(0.9, 0.3, 0.3, 1.0),   # red
    WORK        => RGBAf(0.6, 0.4, 0.7, 1.0),   # purple
    PARK        => RGBAf(0.2, 0.8, 0.4, 1.0),   # bright green
    VACANT      => RGBAf(0.7, 0.7, 0.7, 1.0),   # gray
)

# Ordered land use types matching LandMix tuple positions:
# VACANT=0 → index 1, RESIDENTIAL=1 → index 2, ..., PARK=5 → index 6
const LAND_USE_ORDER = [VACANT, RESIDENTIAL, SHOP, WORK, FARMLAND, PARK]

"""
    setup_land_overlay!(ax, model) -> Observable

Create the land use overlay as an RGBA image on the map axis.
Each cell's color is a weighted blend of land use colors by LandMix fractions.
Returns an Observable of the RGBA color matrix for updates.
"""
function setup_land_overlay!(ax, model)
    grid = model.zone_grid

    # Create observable RGBA image
    colors_obs = Observable(compute_land_colors(grid))

    # Draw as image over the geographic extent
    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)

    # image! expects (x_range, y_range, Matrix{RGBAf}) with matrix indexed [col, row]
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], colors_obs)

    return colors_obs
end

"""
    compute_land_colors(grid) -> Matrix{RGBAf}

Blend land use colors by LandMix fractions for each cell.
A purely residential cell gets yellow; a 50/50 residential/shop cell gets orange.
Overall alpha = 0.4 for map transparency (roads visible underneath).
"""
function compute_land_colors(grid::ZoneGrid)
    # image! indexes as [x, y] = [col, row], so matrix is (cols × rows)
    colors = Matrix{RGBAf}(undef, grid.cols, grid.rows)

    # Pre-extract base RGB values for efficiency
    base_r = [LAND_USE_COLORS[lu].r for lu in LAND_USE_ORDER]
    base_g = [LAND_USE_COLORS[lu].g for lu in LAND_USE_ORDER]
    base_b = [LAND_USE_COLORS[lu].b for lu in LAND_USE_ORDER]

    for r in 1:grid.rows, c in 1:grid.cols
        mix = grid.parcels[r, c].land_mix

        # Weighted blend of RGB channels using LandMix fractions
        # mix is NTuple{6, Float64} indexed 1–6 matching LAND_USE_ORDER
        cr = 0.0f0
        cg = 0.0f0
        cb = 0.0f0
        total_frac = 0.0f0
        for i in 1:6
            f = Float32(mix[i])
            f <= 0.0f0 && continue
            cr += f * base_r[i]
            cg += f * base_g[i]
            cb += f * base_b[i]
            total_frac += f
        end

        # Normalize if fractions don't sum to 1.0 (shouldn't happen, but safety)
        if total_frac > 0.0f0
            cr /= total_frac
            cg /= total_frac
            cb /= total_frac
        else
            cr, cg, cb = 0.7f0, 0.7f0, 0.7f0  # fallback gray
        end

        # Overall alpha: populated/developed cells slightly more opaque
        pop = grid.parcels[r, c].population
        alpha = pop > 0 ? 0.45f0 : 0.3f0

        colors[c, r] = RGBAf(cr, cg, cb, alpha)
    end

    return colors
end

"""
    update_land_overlay!(colors_obs, grid)

Update the RGBA land use overlay with current grid state.
"""
function update_land_overlay!(colors_obs, grid::ZoneGrid)
    colors_obs[] = compute_land_colors(grid)
end
