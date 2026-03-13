"""
Metal.jl GPU acceleration for grid-level bulk computations on Apple Silicon.

Accelerates the two heaviest per-step operations:
  1. Land value computation — stencil (neighbor pop sum) + element-wise formula
  2. Development pressure   — same stencil + element-wise scoring

Architecture:
  - CPU `LandParcel` structs remain the source of truth
  - GPU arrays are pre-allocated MtlMatrix views, synced each step
  - Unified memory on Apple Silicon (M4 Pro) means near-zero CPU↔GPU transfer cost
  - KernelAbstractions.jl kernels for the stencil operation (portable Metal/CPU)
  - Broadcasts on MtlArrays for element-wise arithmetic (simpler than custom kernels)

Fallback:
  - If Metal.jl is not functional, `GPU_AVAILABLE = false`
  - All call sites check this flag and fall back to existing CPU code
  - Both paths produce numerically equivalent results (Float32 vs Float64 precision)
"""

using Metal
using KernelAbstractions

# Runtime GPU availability — safe on non-Apple platforms where Metal loads but isn't functional
const GPU_AVAILABLE = try
    Metal.functional()
catch
    false
end

"""
    GPUGridState

Pre-allocated GPU buffers for grid computations.
Created once at model init via `build_gpu_state`, synced before each step.

Fields are MtlMatrix{Float32} (GPU float) or MtlArray{Float32,3} for 3D data.
Layout matches grid indexing: [row, col].
"""
mutable struct GPUGridState
    rows::Int
    cols::Int

    # Static (computed once at init, never change)
    d_center::MtlMatrix{Float32}       # Haversine distance to town center (km)
    has_road::MtlMatrix{Float32}       # Road access: 1.0 if nearest_node > 0, else 0.5

    # Dynamic (synced from CPU each step)
    population::MtlMatrix{Float32}     # Cell population (Float32 for GPU arithmetic)
    transit_scores::MtlMatrix{Float32} # Transit accessibility 0.0–1.0
    land_frac::MtlArray{Float32,3}     # Land use fractions, shape (6, rows, cols)
                                        # dim1 indexed by Int(LandUse)+1:
                                        # 1=VACANT, 2=RES, 3=SHOP, 4=WORK, 5=FARM, 6=PARK

    # Output (computed on GPU, read back to CPU)
    land_values::MtlMatrix{Float32}
    dev_pressure::MtlMatrix{Float32}
    pop_sums::MtlMatrix{Float32}       # Intermediate: stencil output (neighbor pop sum)
end


# ── Build & Sync ──────────────────────────────────────────────

"""
    build_gpu_state(grid::ZoneGrid, cfg::SimConfig) -> GPUGridState

Allocate GPU buffers and populate static arrays. Call once at model init.
"""
function build_gpu_state(grid::ZoneGrid, cfg::SimConfig)
    R, C = grid.rows, grid.cols

    # Pre-compute static arrays on CPU, then upload
    d_center = Matrix{Float32}(undef, R, C)
    has_road = Matrix{Float32}(undef, R, C)

    for r in 1:R, c in 1:C
        p = grid.parcels[r, c]
        # Use pre-computed distance (Phase 12C, set by precompute_static_fields!)
        d_center[r, c] = Float32(p.distance_to_center_km)
        has_road[r, c] = p.nearest_node > 0 ? 1.0f0 : 0.5f0
    end

    # Extract current dynamic state
    pop, ts, lf = _extract_grid_arrays(grid, R, C)

    GPUGridState(
        R, C,
        MtlMatrix{Float32}(d_center),
        MtlMatrix{Float32}(has_road),
        MtlMatrix{Float32}(pop),
        MtlMatrix{Float32}(ts),
        MtlArray{Float32}(lf),
        MtlMatrix{Float32}(zeros(Float32, R, C)),  # land_values
        MtlMatrix{Float32}(zeros(Float32, R, C)),  # dev_pressure
        MtlMatrix{Float32}(zeros(Float32, R, C)),  # pop_sums
    )
end

"""
    sync_to_gpu!(gpu::GPUGridState, grid::ZoneGrid)

Copy dynamic grid data (population, transit scores, land fractions) to GPU buffers.
Call before running GPU computations each step.
"""
function sync_to_gpu!(gpu::GPUGridState, grid::ZoneGrid)
    pop, ts, lf = _extract_grid_arrays(grid, gpu.rows, gpu.cols)

    # copyto! with MtlArray as destination for efficient transfer
    copyto!(gpu.population, MtlMatrix{Float32}(pop))
    copyto!(gpu.transit_scores, MtlMatrix{Float32}(ts))
    copyto!(gpu.land_frac, MtlArray{Float32}(lf))
end

"""
    sync_land_values_to_cpu!(grid::ZoneGrid, gpu::GPUGridState)

Write computed land values from GPU back to CPU grid parcels.
"""
function sync_land_values_to_cpu!(grid::ZoneGrid, gpu::GPUGridState)
    vals = Array(gpu.land_values)
    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].land_value = Float64(vals[r, c])
    end
end

"""
    sync_dev_pressure_to_cpu!(grid::ZoneGrid, gpu::GPUGridState)

Write computed development pressure from GPU back to CPU grid parcels.
"""
function sync_dev_pressure_to_cpu!(grid::ZoneGrid, gpu::GPUGridState)
    pressure = Array(gpu.dev_pressure)
    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].development_pressure = Float64(pressure[r, c])
    end
end

"""Extract dynamic grid data into CPU matrices for GPU upload."""
function _extract_grid_arrays(grid::ZoneGrid, R::Int, C::Int)
    pop = Matrix{Float32}(undef, R, C)
    ts  = Matrix{Float32}(undef, R, C)
    lf  = Array{Float32,3}(undef, 6, R, C)

    for r in 1:R, c in 1:C
        p = grid.parcels[r, c]
        pop[r, c] = Float32(p.population)
        ts[r, c]  = Float32(p.transit_score)
        for i in 1:6
            lf[i, r, c] = Float32(p.land_mix[i])
        end
    end

    return pop, ts, lf
end


# ── GPU Kernels (KernelAbstractions — portable Metal/CPU) ─────

"""
Stencil kernel: for each cell, sum population in a (2×radius+1)² neighborhood.
This is the most expensive operation per step — O(rows × cols × (2r+1)²).
GPU parallelizes across all 40k cells simultaneously.
"""
@kernel function _ka_pop_stencil!(out, @Const(pop), rows::Int32, cols::Int32, radius::Int32)
    r, c = @index(Global, NTuple)

    total = 0.0f0
    for dr in -radius:radius
        nr = r + dr
        (1 <= nr <= rows) || continue
        for dc in -radius:radius
            nc = c + dc
            if 1 <= nc <= cols
                total += pop[nr, nc]
            end
        end
    end

    out[r, c] = total
end


# ── High-level GPU computation functions ──────────────────────

"""
    gpu_update_land_values!(gpu::GPUGridState, cfg::SimConfig)

Compute land values on GPU:
1. Stencil kernel → neighbor population sums
2. Broadcasts → centrality, transit premium, agglomeration, land use multiplier
3. Result in gpu.land_values
"""
function gpu_update_land_values!(gpu::GPUGridState, cfg::SimConfig)
    R, C = Int32(gpu.rows), Int32(gpu.cols)
    backend = MetalBackend()

    # Step 1: Stencil for neighbor population sums (radius=4 → 200m at 50m cells)
    kernel = _ka_pop_stencil!(backend)
    kernel(gpu.pop_sums, gpu.population, R, C, Int32(4), ndrange=(Int(R), Int(C)))
    KernelAbstractions.synchronize(backend)

    # Step 2: Element-wise land value formula using GPU broadcasts
    # All operations happen on MtlArrays — the GPU handles the parallelism.
    # Normalize by max neighborhood pop sum (matches CPU nearby_population)
    max_pop = max(1.0f0, Float32(maximum(Array(gpu.pop_sums))))
    v_base = Float32(cfg.v_base)
    k_center = Float32(cfg.k_center)
    alpha_t = Float32(cfg.alpha_transit)
    alpha_p = Float32(cfg.alpha_pop)

    # V = v_base × centrality × transit × agglomeration × use_mult
    # centrality = 1 + k_center / (1 + d_center)
    centrality = @. 1.0f0 + k_center / (1.0f0 + gpu.d_center)

    # transit = 1 + α_transit × transit_score
    transit = @. 1.0f0 + alpha_t * gpu.transit_scores

    # agglomeration = 1 + α_pop × (pop_sum / max_pop)
    agglom = @. 1.0f0 + alpha_p * (gpu.pop_sums / max_pop)

    # use_mult = Σ fraction[i] × type_mult[i]
    # Type multipliers in LandMix order:
    #   idx 1=VACANT(1.0), 2=RES(1.0), 3=SHOP(1.5), 4=WORK(0.8), 5=FARM(0.3), 6=PARK(1.0)
    # Compute as matrix multiply: use_mult = type_mults' × land_frac (along dim 1)
    type_mults = MtlArray(Float32[1.0, 1.0, 1.5, 0.8, 0.3, 1.0])
    frac_2d = reshape(gpu.land_frac, 6, Int(R) * Int(C))    # 6 × (R×C)
    um_flat = type_mults' * frac_2d                          # 1 × (R×C) — GPU matmul
    use_mult = reshape(um_flat, Int(R), Int(C))              # R × C

    # Final formula (all on GPU)
    gpu.land_values .= v_base .* centrality .* transit .* agglom .* use_mult

    return nothing
end

"""
    gpu_update_dev_pressure!(gpu::GPUGridState, cfg::SimConfig)

Compute development pressure on GPU.
Reuses pop_sums from the preceding land value computation.

Logic:
- Cells where dominant use is RES/SHOP/WORK → pressure = 0 (already developed)
- Others: P = clamp(w_pop×pop_score + w_road×road - w_value×(V/cost) - w_zone×penalty, 0, 1)
"""
function gpu_update_dev_pressure!(gpu::GPUGridState, cfg::SimConfig)
    R, C = Int(gpu.rows), Int(gpu.cols)

    # Normalize by max neighborhood pop sum (matches CPU nearby_population)
    max_pop = max(1.0f0, Float32(maximum(Array(gpu.pop_sums))))
    w_pop = Float32(cfg.w_pop)
    w_road = Float32(cfg.w_road)
    w_val = Float32(cfg.w_value)
    w_zone = Float32(cfg.w_zone)
    bcost = Float32(cfg.build_cost)

    # Determine which cells are "developed" (dominant in RES/SHOP/WORK = indices 2,3,4)
    # A cell is developed if max(RES, SHOP, WORK fracs) > max(VACANT, FARM, PARK fracs)
    dev_frac = gpu.land_frac[2:4, :, :]                         # 3×R×C
    other_frac = cat(gpu.land_frac[1:1, :, :],
                     gpu.land_frac[5:6, :, :], dims=1)          # 3×R×C
    max_dev = dropdims(maximum(dev_frac, dims=1), dims=1)       # R×C
    max_other = dropdims(maximum(other_frac, dims=1), dims=1)   # R×C
    is_developed = max_dev .> max_other                          # R×C Bool

    # Population score
    pop_score = gpu.pop_sums ./ max_pop

    # Value score
    value_score = clamp.(gpu.land_values ./ bcost, 0.0f0, 1.0f0)

    # Zone penalty: 0.8 if PARK is dominant undeveloped, 0.1 if FARM, 0 otherwise
    # PARK = index 6, FARM = index 5
    park_frac = reshape(gpu.land_frac[6:6, :, :], R, C)
    farm_frac = reshape(gpu.land_frac[5:5, :, :], R, C)
    zone_pen = ifelse.(park_frac .>= farm_frac, 0.8f0, 0.1f0)
    # VACANT (neither PARK nor FARM dominant among undeveloped) → 0.0
    vacant_frac = reshape(gpu.land_frac[1:1, :, :], R, C)
    zone_pen = ifelse.(vacant_frac .> max.(park_frac, farm_frac), 0.0f0, zone_pen)

    # Raw pressure
    raw_p = w_pop .* pop_score .+ w_road .* gpu.has_road .+
            w_val .* value_score .- w_zone .* zone_pen

    # Clamp and zero out developed cells
    gpu.dev_pressure .= ifelse.(is_developed, 0.0f0, clamp.(raw_p, 0.0f0, 1.0f0))

    return nothing
end
