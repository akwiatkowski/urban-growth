"""
Raster utilities for data map exports.

Provides Gaussian smoothing, data matrix construction from the zone grid,
and PNG-only save helper. Used by data maps (population, land value,
accessibility, etc.) which render grid matrices via `image!()`.

SVG output is dropped for data maps — the data layer is inherently raster
(a matrix rendered by `image!()`), so SVG just embeds a huge bitmap anyway.
Charts and the transport map keep SVG+PNG via `_save_dual()`.
"""

using UrbanGrowth: ZoneGrid

# ── Gaussian smoothing ───────────────────────────────────────────────────────

"""
    gaussian_smooth(matrix::Matrix{Float64}, σ::Float64) -> Matrix{Float64}

2D Gaussian blur via direct convolution. The kernel radius is `ceil(3σ)`,
capturing 99.7% of the Gaussian distribution.

Edge handling: partial kernel normalization — at borders, only the kernel
weights that overlap the matrix are summed, then the result is divided by
their sum. This avoids darkening at edges.

Performance: For a 200×200 grid with σ=3 (radius 9, 19×19 kernel),
the total ops are ~14M — runs in <100ms on M4 Pro. No FFT needed.

# Arguments
- `matrix`: input data (e.g., population per cell)
- `σ`: standard deviation in grid cells. Typical values:
  - σ=2 (100m at 50m cells): tight, preserves gradients
  - σ=3 (150m): moderate, good for population/satisfaction
  - σ=4 (200m): broad, good for coverage/accessibility zones
"""
function gaussian_smooth(matrix::Matrix{Float64}, σ::Float64)
    σ > 0 || return copy(matrix)

    r = ceil(Int, 3σ)  # kernel radius: 3σ captures 99.7% of the distribution
    # Pre-compute 2D Gaussian kernel
    kernel = Matrix{Float64}(undef, 2r + 1, 2r + 1)
    inv_2σ2 = 1.0 / (2σ^2)
    for di in -r:r, dj in -r:r
        kernel[di + r + 1, dj + r + 1] = exp(-(di^2 + dj^2) * inv_2σ2)
    end
    kernel ./= sum(kernel)  # normalize so sum = 1 (preserves total mass)

    rows, cols = size(matrix)
    result = zeros(Float64, rows, cols)

    for i in 1:rows, j in 1:cols
        val = 0.0
        w_sum = 0.0  # track weight for edge normalization
        for di in -r:r, dj in -r:r
            ni, nj = i + di, j + dj
            if 1 <= ni <= rows && 1 <= nj <= cols
                k = kernel[di + r + 1, dj + r + 1]
                val += matrix[ni, nj] * k
                w_sum += k
            end
        end
        # Normalize by actual weight sum at edges (partial kernel)
        result[i, j] = w_sum > 0 ? val / w_sum : 0.0
    end
    return result
end

# ── Data matrix construction ─────────────────────────────────────────────────

"""
    build_data_matrix(grid::ZoneGrid, accessor::Function;
                      smooth_σ::Float64=0.0) -> Matrix{Float64}

Build a cols×rows matrix from the zone grid by applying `accessor` to each
parcel. The resulting matrix is oriented for Makie's `image!()` function:
`mat[col, row]` maps to `(lon, lat)`.

Optionally applies Gaussian smoothing with the given σ.

# Arguments
- `grid`: the simulation zone grid
- `accessor`: function `(parcel) -> Float64` extracting the value to map
- `smooth_σ`: Gaussian smoothing σ in grid cells (0 = no smoothing)

# Example
```julia
# Population density with moderate smoothing
pop_mat = build_data_matrix(grid, p -> Float64(p.population); smooth_σ=3.0)
```
"""
function build_data_matrix(grid::ZoneGrid, accessor::Function;
                           smooth_σ::Float64=0.0)
    mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        mat[c, r] = accessor(grid.parcels[r, c])
    end
    if smooth_σ > 0
        mat = gaussian_smooth(mat, smooth_σ)
    end
    return mat
end

# ── PNG-only save ────────────────────────────────────────────────────────────

"""
    _save_png(path_base::String, fig; px_per_unit::Int=3)

Save figure as PNG only (no SVG). Uses higher pixel density than `_save_dual`
for crisp details when zooming into data maps.

Data maps are inherently raster (matrix → `image!()`), so SVG just embeds
a bitmap — no benefit to vector output.

Default `px_per_unit=3` yields ~9000×9000 px for a 3000×3000 figure,
providing good detail for zooming into neighborhoods.
"""
function _save_png(path_base::String, fig; px_per_unit::Int=3)
    save(path_base * ".png", fig; px_per_unit = px_per_unit)
end
