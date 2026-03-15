<!-- Generated and maintained by Claude -->
<!-- Completed phases moved to DONE.md -->

# Urban Growth ABM v2 — Active Plan

## Phase 18: Organic Growth — Young/Mature Agents + Construction ✅

**Completed 2026-03-15.** All 6 sub-phases implemented:
- **18A** ✅ Agent struct + config changes (maturity, settled_step, location_preference)
- **18B** ✅ Construction system (find_construction_sites, execute_construction!)
- **18C** ✅ Agent lifecycle (merge_similar_agents!, promote_young_agents!)
- **18D** ✅ New growth flow (two-pool lifecycle replaces weight inflation)
- **18E** ✅ Preference-adjusted settlement weights (urban/suburban/village)
- **18F** ✅ Metrics + JSON export (construction events, agent pool counts)
- **18G** ✅ Verified: all weight-dependent code still works (weights stable, no changes needed)

Tests: 65,856 pass. No regressions.

---

## Phase 16 — Deferred Items

- **16F**: Growth-only task type (`transport_mode: growth` scenario YAML + `export_growth_frame.jl`)
- **16I**: ~~README updates~~ (done)

---

## Phase 17: GPU Grid Expansion + CPU Threading for Graph Ops

**Goal**: Maximize compute throughput — expand Metal kernels for grid-parallel work, add multi-threaded graph ops where beneficial.

**Revised after code analysis (2026-03-14):**
- B1 (walking sheds): already threaded — verify `JULIA_NUM_THREADS` is set
- B2 (transit matrix): dropped — n=77 stops, <1ms total, threading overhead exceeds benefit
- A3 (congestion): dropped — ~1000 agents × 4 rings, ~20ms, not worth GPU complexity
- A2 (land transitions): moved from GPU → CPU threading — heavy branching kills GPU occupancy

### 17A: GPU Neighborhood Stats Kernel

**Current:** `update_neighborhood_stats!` in `neighborhood.jl:26-61` — single-threaded nested loop, 40k cells × 169 neighbors = 6.8M cell accesses. **50-100ms/step.**

**Approach:** Add a new KernelAbstractions stencil kernel to `gpu_grid.jl`, following the existing `_ka_pop_stencil!` pattern. The current stencil only computes population sum at radius-4. The new kernel computes 4 outputs in one pass:

```julia
@kernel function _ka_neighborhood_stencil!(
    out_pop4, out_green4, out_service4, out_pop6,
    @Const(population), @Const(land_frac),  # land_frac is (6, rows, cols)
    rows::Int32, cols::Int32)
    r, c = @index(Global, NTuple)
    pop4 = 0.0f0; pop6 = 0.0f0
    green = 0.0f0; service = 0.0f0; count4 = 0f0

    for dr in Int32(-6):Int32(6), dc in Int32(-6):Int32(6)
        nr, nc = r + dr, c + dc
        (1 <= nr <= rows && 1 <= nc <= cols) || continue
        p = population[nr, nc]
        pop6 += p
        if -4 <= dr <= 4 && -4 <= dc <= 4
            pop4 += p
            # PARK=5, FARMLAND=1 in LandUse enum → indices in land_frac
            green += land_frac[5, nr, nc] + land_frac[1, nr, nc]
            # SHOP=3
            service += land_frac[3, nr, nc]
            count4 += 1.0f0
        end
    end

    out_pop4[r, c] = pop4
    out_green4[r, c] = count4 > 0f0 ? green / count4 : 0.0f0
    out_service4[r, c] = count4 > 0f0 ? service / count4 : 0.0f0
    out_pop6[r, c] = pop6
end
```

**Implementation steps:**

- [ ] A1a: Add 4 output `MtlMatrix{Float32}` buffers to `GPUGridState`: `nb_pop4`, `nb_green4`, `nb_service4`, `nb_pop6`. **Expected: 50-100ms → 10-20ms (3-5×).**
- [ ] A1b: Write `_ka_neighborhood_stencil!` kernel (dual radius-4/6, 4 outputs)
- [ ] A1c: Write `gpu_update_neighborhood_stats!(gpu)` wrapper — launches kernel, syncs results back to `LandParcel` fields
- [ ] A1d: Batch with existing GPU pass — call neighborhood stencil in same upload/download cycle as land values. Saves ~5-10ms sync overhead by reusing already-uploaded `population` and `land_frac` arrays
- [ ] A1e: CPU fallback — existing `update_neighborhood_stats!` remains as fallback in the `catch` block
- [ ] A1f: Verify numerical equivalence (Float32 GPU vs Float64 CPU, tolerance <5% relative)

### 17B: CPU-Threaded Land Transitions

**Current:** `apply_land_transitions!` in `land_dynamics.jl:102-175` — two-phase approach: (1) scan all cells for transition decisions → collect into Vector, (2) apply transitions sequentially. Phase 1 is embarrassingly parallel (read-only on parcel state). **50-100ms/step.**

**Why not GPU:** Decision phase has 4 conditional branches with early exits, neighborhood reads (radius-2 for shop adjacency check), and `rand()` calls. GPU warp divergence would kill performance. CPU threading is the right fit.

**Approach:** Thread the decision scan (phase 1), keep sequential apply (phase 2):

- [ ] B1a: Partition grid rows into `nthreads()` chunks. **Expected: 50-100ms → 15-30ms (2-4× with 8 threads).**
- [ ] B1b: Each thread collects transitions into thread-local Vector (no locks needed)
- [ ] B1c: Thread-safe RNG — use seeded `Xoshiro` per-thread or `Random.TaskLocalRNG()` to avoid contention on global RNG
- [ ] B1d: Verify: transitions identical to sequential version (same seed → same results)

### 17C: Verify Walking Shed Threading

**Current:** `compute_all_walking_sheds!` in `walking_shed.jl:101` already uses `Threads.@threads`. Pre-allocated result vector, each thread writes to distinct index. **Correctly parallelized.**

- [ ] C1: Add `JULIA_NUM_THREADS=auto` to Makefile targets (or document in README)
- [ ] C2: Add startup log: `@info "Julia threads" n=Threads.nthreads()`
- [ ] C3: Verify: compare walking shed wall time with 1 thread vs `auto` — **Expected: 1-2s → 150-300ms (5-8×)**

### 17D: Thread Route Candidate Generation

**Current:** `_bootstrap_routes!` in `bus_optimizer.jl:140-142` calls three independent generators sequentially. **100-300ms every 2 steps.**

- [ ] D1a: Replace sequential calls with `@spawn`/`fetch` in `_bootstrap_routes!`. **Expected: 100-300ms → 40-100ms (2-3×).**
- [ ] D1b: Same pattern in `_try_add_new_route!`
- [ ] D1c: Verify thread safety: all three generators only read model state
- [ ] D1d: Thread-safe RNG in generators

### 17E: Cache Route Candidates (Phase 2)

- [ ] E1a: Add `:cached_route_candidates` and `:cached_candidates_pop_hash` to model properties
- [ ] E1b: In `_bootstrap_routes!`: store generated candidates + population hash after Phase 1
- [ ] E1c: In `_try_add_new_route!`: check hash — if unchanged, reuse cached candidates. **Expected: save ~100-200ms on non-first optimization cycles.**
- [ ] E1d: Invalidation: always regenerate after land transitions (transition count > 0)

### 17F: Verification & Benchmarks

- [ ] F1: All existing tests pass (60,522+)
- [ ] F2: Numerical equivalence: GPU neighborhood stats vs CPU (Float32 tolerance <5%)
- [ ] F3: Deterministic transitions: threaded land transitions produce same result set as sequential
- [ ] F4: Benchmark report:

| Operation | Before | After | Method |
|-----------|--------|-------|--------|
| Neighborhood stats | 50-100ms | 10-20ms | GPU stencil (A1) |
| Land transitions | 50-100ms | 15-30ms | CPU threads (B1) |
| Walking sheds | 1-2s | 150-300ms | Already threaded, verify JULIA_NUM_THREADS (C) |
| Route candidates | 100-300ms | 40-100ms | @spawn 3-way (D) |
| Candidate regen (Phase 2) | 100-200ms | ~0ms (cached) | Cache + invalidation (E) |

- [ ] F5: Document `JULIA_NUM_THREADS=auto` in README and Makefile

### Implementation Order

```
C1-C3 (verify threading works — 10 min, biggest potential win)
  → A1a-A1f (GPU neighborhood stencil — reuses existing GPU infra)
    → B1a-B1d (threaded land transitions — straightforward)
      → D1a-D1d (threaded route candidates — simple @spawn)
        → E1a-E1d (candidate caching — low effort)
          → F1-F5 (verification + benchmarks)
```

---

## Dropped Items (after code analysis)

- ~~B2: Thread transit time matrix~~ — n=77 stops, <1ms total. Threading overhead exceeds benefit.
- ~~A3: GPU congestion counting~~ — ~1000 agents × 4 rings, ~20ms. Not worth GPU kernel complexity.
- ~~GPU population coverage map~~ — moderate effort for ~50ms gain. Deferred.

---

## Future — Agent Demographics + Dynamic Work Assignment

Significant model extensions deferred until core dynamics are validated:
- **F1: Household Types** — :single, :couple, :family, :elderly with differentiated behavior
- **F2: Dynamic Work Assignment** — annual job-change probability (~5%), gravity model re-assignment
