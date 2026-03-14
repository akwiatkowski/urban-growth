"""
New data map exports (Phase 11E): transit comparison, commute flow,
land use change, energy intensity, satisfaction.

All data maps are PNG-only (raster data via `image!()`) with Gaussian
smoothing and the base layer for geographic context.

Requires `raster_utils.jl` and `base_layer.jl` to be included first.
"""

using Statistics: quantile, mean
using UrbanGrowth: fraction, RESIDENTIAL, LandMix

# ── E1: Transit vs car comparison map ───────────────────────────────────────

"""
    export_transit_comparison_map(model, output_dir)

For each populated cell, shows how transit (walk/cycle/bus/train) compares
to car for commuting. Green = transit competitive, red = car much faster.

Ratio = best_non_car_time / car_time. Ratio < 1.0 means transit is faster.
"""
function export_transit_comparison_map(model, output_dir)
    grid = model.zone_grid
    cfg = model.config
    fig, ax = _data_map_figure(grid,
        "Transit Competitiveness — $(cfg.location_name)")

    # Build per-cell average time ratio from agents
    # cell_key → (sum_of_ratios, count)
    cell_ratios = Dict{Tuple{Int,Int}, Tuple{Float64, Float64}}()
    for agent in allagents(model)
        agent isa Resident || continue
        hz = agent.home_zone
        d_km = agent.cached_commute_km
        d_km > 0.01 || continue  # skip zero-distance

        # Car reference time
        car_time = (d_km / cfg.car_speed_kmh) * 60.0 + cfg.car_parking_min
        car_time > 0.01 || continue

        # Agent's actual commute time (whatever mode they chose)
        agent_time = agent.commute_time
        agent_time > 0.01 || continue

        if agent.commute_mode == :car
            # For car users, estimate what transit would take
            # Use transit_score as proxy: low score = transit much slower
            ts = grid.parcels[hz[1], hz[2]].transit_score
            # Rough estimate: if transit_score is 0, transit takes 3x car time
            # if transit_score is 1, transit takes same as car
            ratio = 1.0 + 2.0 * (1.0 - clamp(ts, 0.0, 1.0))
        else
            # Non-car users: actual ratio
            ratio = agent_time / car_time
        end

        w = agent.weight
        prev = get(cell_ratios, hz, (0.0, 0.0))
        cell_ratios[hz] = (prev[1] + ratio * w, prev[2] + w)
    end

    # Build ratio matrix directly from aggregated agent data
    ratio_mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        rc = (r, c)
        if haskey(cell_ratios, rc) && cell_ratios[rc][2] > 0
            ratio_mat[c, r] = cell_ratios[rc][1] / cell_ratios[rc][2]
        else
            ratio_mat[c, r] = 0.0  # will be gray (no data)
        end
    end
    ratio_mat = gaussian_smooth(ratio_mat, 3.0)

    # RGBA: green (ratio < 1.0 = transit faster) → yellow (1.5) → red (> 2.5)
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(ratio_mat)...)
    for i in eachindex(ratio_mat)
        v = ratio_mat[i]
        if isnan(v) || v == 0.0
            color_mat[i] = RGBAf(0.5, 0.5, 0.5, 1.0)  # mid gray: no data
        else
            # Map ratio 0.5→3.0 to green→red
            t = clamp((v - 0.5) / 2.5, 0.0, 1.0)
            r = clamp(2t, 0.0, 1.0)
            g = clamp(2(1 - t), 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, 0.15, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(0.5, 0.5, 0.5, 1.0))],
        ["Transit faster (< 1.0)",
         "Comparable (~1.5×)",
         "Car much faster (> 2.5×)",
         "No data"],
        "Time Ratio", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "transit_comparison_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── E2: Commute flow map ────────────────────────────────────────────────────

"""
    export_commute_flow_map(model, output_dir)

Visualization of dominant commute corridors. Lines from home zones to work
zones, width proportional to flow count. Shows spatial mismatch between
housing and employment.
"""
function export_commute_flow_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Commute Flow Corridors — $(model.config.location_name)")

    # Subtle land use overlay for context
    colors = compute_land_colors(grid)
    lons, lats = _grid_ranges(grid)
    # Very faint land use background
    faint_colors = Matrix{RGBAf}(undef, size(colors)...)
    for i in eachindex(colors)
        c = colors[i]
        faint_colors[i] = RGBAf(c.r, c.g, c.b, 0.15)
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], faint_colors)

    # Group agents by (home_zone, work_zone) pairs (weighted)
    flows = Dict{Tuple{Tuple{Int,Int}, Tuple{Int,Int}}, Float64}()
    for agent in allagents(model)
        agent isa Resident || continue
        hz = agent.home_zone
        wz = agent.work_zone
        hz == wz && continue  # skip same-zone commutes
        key = (hz, wz)
        flows[key] = get(flows, key, 0.0) + agent.weight
    end

    isempty(flows) && (return joinpath(output_dir, "commute_flow_map.png"))

    # Keep top 50 flows (or flows > 5% of max) to avoid clutter
    max_flow = maximum(values(flows))
    threshold = max(1.0, max_flow * 0.05)
    significant_flows = sort(collect(flows), by = kv -> -kv[2])
    significant_flows = significant_flows[1:min(50, length(significant_flows))]
    significant_flows = filter(kv -> kv[2] >= threshold, significant_flows)

    # Draw flow lines
    for ((hz, wz), count) in significant_flows
        # Get center coordinates of home and work cells
        (1 <= hz[1] <= grid.rows && 1 <= hz[2] <= grid.cols) || continue
        (1 <= wz[1] <= grid.rows && 1 <= wz[2] <= grid.cols) || continue

        h_parcel = grid.parcels[hz[1], hz[2]]
        w_parcel = grid.parcels[wz[1], wz[2]]

        # Line width scales with flow count (log scale for readability)
        lw = 1.0 + log2(max(1, count))

        # Alpha: heavier flows more visible
        α = clamp(0.3 + 0.4 * (count / max_flow), 0.3, 0.8)

        # Color: blue→purple gradient based on flow strength
        t = clamp(count / max_flow, 0.0, 1.0)
        color = RGBAf(0.3 + 0.5t, 0.1, 0.7 - 0.3t, α)

        lines!(ax, [h_parcel.center_lon, w_parcel.center_lon],
                   [h_parcel.center_lat, w_parcel.center_lat];
            color = color, linewidth = lw)
    end

    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [LineElement(color = RGBAf(0.3, 0.1, 0.7, 0.5), linewidth = 1),
         LineElement(color = RGBAf(0.5, 0.1, 0.6, 0.6), linewidth = 2),
         LineElement(color = RGBAf(0.8, 0.1, 0.4, 0.8), linewidth = 4)],
        ["Few commuters", "Moderate flow", "Major corridor"],
        "Commute Flows", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "commute_flow_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── E3: Land use change map ─────────────────────────────────────────────────

"""
    export_land_use_change_map(model, output_dir)

Residential fraction change since simulation start. Red = new residential
(urbanization), blue = lost residential, gray = no change.

Requires `model.initial_land_mixes` to be set at init (Phase 11E).
"""
function export_land_use_change_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Land Use Change — $(model.config.location_name)")

    initial = model.initial_land_mixes
    if initial === nothing
        @warn "initial_land_mixes not set — skipping land use change map"
        return joinpath(output_dir, "land_use_change_map.png")
    end

    # Compute change in residential fraction (current - initial)
    change_mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        current_res = fraction(grid.parcels[r, c].land_mix, RESIDENTIAL)
        initial_res = fraction(initial[r, c], RESIDENTIAL)
        change_mat[c, r] = current_res - initial_res
    end
    change_mat = gaussian_smooth(change_mat, 2.0)

    # Diverging colormap: red (urbanized, +) ← gray (no change) → blue (de-urbanized, -)
    max_change = max(0.01, maximum(abs, change_mat))
    scale = min(max_change, 0.5)  # cap scale at ±0.5

    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(change_mat)...)
    for i in eachindex(change_mat)
        v = change_mat[i]
        t = clamp(v / scale, -1.0, 1.0)
        if abs(t) < 0.05
            color_mat[i] = RGBAf(0.92, 0.92, 0.92, 1.0)  # no change: light gray
        elseif t > 0
            # Red: new residential (urbanization)
            color_mat[i] = RGBAf(0.8 + 0.2t, 0.2(1 - t), 0.2(1 - t), 0.85)
        else
            # Blue: lost residential
            at = abs(t)
            color_mat[i] = RGBAf(0.2(1 - at), 0.2(1 - at), 0.8 + 0.2at, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(1.0, 0.0, 0.0, 0.85)),
         PolyElement(color = RGBAf(0.92, 0.92, 0.92, 1.0)),
         PolyElement(color = RGBAf(0.0, 0.0, 1.0, 0.85))],
        ["Urbanized (+residential)", "No change", "De-urbanized (-residential)"],
        "Change", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "land_use_change_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── E4: Energy intensity map ────────────────────────────────────────────────

"""
    export_energy_intensity_map(model, output_dir)

Per-capita transport energy consumption per cell. Red = car-dependent
long-commute neighborhoods, yellow = walkable/cyclable areas.

Energy = commute_km × 2 (round trip) × energy_rate[mode] / cell_pop
"""
function export_energy_intensity_map(model, output_dir)
    grid = model.zone_grid
    cfg = model.config
    fig, ax = _data_map_figure(grid,
        "Transport Energy Intensity — $(cfg.location_name)")

    # Accumulate per-cell energy from agents (weighted)
    cell_energy = Dict{Tuple{Int,Int}, Float64}()
    cell_count = Dict{Tuple{Int,Int}, Float64}()

    energy_rates = Dict{Symbol, Float64}(
        :car => cfg.energy_car,
        :bus => cfg.energy_bus,
        :train => cfg.energy_train,
        :cycle => cfg.energy_cycle,
        :walk => cfg.energy_walk,
    )

    for agent in allagents(model)
        agent isa Resident || continue
        hz = agent.home_zone
        w = agent.weight
        rate = get(energy_rates, agent.commute_mode, cfg.energy_car)
        energy = agent.cached_commute_km * 2.0 * rate * w  # round trip kWh × weight
        cell_energy[hz] = get(cell_energy, hz, 0.0) + energy
        cell_count[hz] = get(cell_count, hz, 0.0) + w
    end

    # Build per-capita energy matrix
    energy_mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        rc = (r, c)
        if haskey(cell_count, rc) && cell_count[rc] > 0
            energy_mat[c, r] = cell_energy[rc] / cell_count[rc]
        else
            energy_mat[c, r] = NaN
        end
    end
    # Replace NaN with 0 for smoothing (NaN breaks convolution)
    nan_mask = isnan.(energy_mat)
    energy_mat[nan_mask] .= 0.0
    energy_mat = gaussian_smooth(energy_mat, 3.0)

    # Quantile normalization
    nonzero = filter(x -> x > 0.001, vec(energy_mat))
    clip_max = isempty(nonzero) ? 1.0 : quantile(nonzero, 0.95)

    # RGBA: YlOrRd — yellow (low energy) → red (high energy), gray for uninhabited
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(energy_mat)...)
    for i in eachindex(energy_mat)
        v = energy_mat[i]
        if v < 0.001
            color_mat[i] = RGBAf(0.92, 0.92, 0.92, 1.0)  # light gray
        else
            t = clamp(v / clip_max, 0.0, 1.0)
            # Yellow → Orange → Red
            r = clamp(1.0, 0.0, 1.0)
            g = clamp(1.0 - 0.7t, 0.0, 1.0)
            b = clamp(0.2 - 0.2t, 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, b, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(1.0, 1.0, 0.2, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.5, 0.1, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.0, 0.0, 0.85)),
         PolyElement(color = RGBAf(0.92, 0.92, 0.92, 1.0))],
        ["Low (walkable/cyclable)",
         "Moderate",
         "High (car-dependent)",
         "Uninhabited"],
        "kWh/capita/step", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "energy_intensity_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── E5: Satisfaction heatmap ────────────────────────────────────────────────

"""
    export_satisfaction_map(model, output_dir)

Average resident satisfaction per cell. Red = low satisfaction (problem
neighborhoods), green = high satisfaction. Helps identify areas needing
transit or amenity investment.
"""
function export_satisfaction_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Resident Satisfaction — $(model.config.location_name)")

    # Accumulate per-cell satisfaction from agents (weighted)
    cell_sat_sum = Dict{Tuple{Int,Int}, Float64}()
    cell_sat_count = Dict{Tuple{Int,Int}, Float64}()

    for agent in allagents(model)
        agent isa Resident || continue
        hz = agent.home_zone
        w = agent.weight
        cell_sat_sum[hz] = get(cell_sat_sum, hz, 0.0) + agent.satisfaction * w
        cell_sat_count[hz] = get(cell_sat_count, hz, 0.0) + w
    end

    # Build average satisfaction matrix
    sat_mat = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        rc = (r, c)
        if haskey(cell_sat_count, rc) && cell_sat_count[rc] > 0
            sat_mat[c, r] = cell_sat_sum[rc] / cell_sat_count[rc]
        else
            sat_mat[c, r] = NaN
        end
    end
    # Replace NaN for smoothing
    nan_mask = isnan.(sat_mat)
    sat_mat[nan_mask] .= 0.0
    sat_mat = gaussian_smooth(sat_mat, 3.0)

    # RGBA: RdYlGn — red (low, 0) → yellow (0.5) → green (high, 1.0)
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(sat_mat)...)
    for i in eachindex(sat_mat)
        v = sat_mat[i]
        if v < 0.001  # uninhabited
            color_mat[i] = RGBAf(0.5, 0.5, 0.5, 1.0)  # mid gray
        else
            t = clamp(v, 0.0, 1.0)
            # Red (0) → Yellow (0.5) → Green (1.0)
            r = clamp(2(1 - t), 0.0, 1.0)
            g = clamp(2t, 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, 0.15, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(0.5, 0.5, 0.5, 1.0))],
        ["High (0.8–1.0)",
         "Moderate (0.5)",
         "Low (0.0–0.2)",
         "Uninhabited"],
        "Satisfaction", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "satisfaction_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end
