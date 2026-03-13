"""
Map exports using CairoMakie.

- **Transport map**: SVG+PNG dual output (vector for A3 print quality)
- **Data maps**: PNG-only output (raster data rendered via `image!()`)

Data maps use Gaussian-smoothed matrices via `build_data_matrix()` from
`raster_utils.jl`, with the base layer from `base_layer.jl` providing
subtle geographic context (roads, railways, place names) without competing
with the data colormap.

These functions are included by `scripts/run_export.jl` (CairoMakie backend),
NOT by the main UrbanGrowth module (which is backend-agnostic).
"""

using Statistics: quantile

"""
    _save_dual(path_base, fig)

Save figure as both SVG and PNG. PNG uses px_per_unit=2 for retina displays.
Used by transport map (SVG needed for A3 print) and charts.
"""
function _save_dual(path_base::String, fig)
    save(path_base * ".svg", fig)
    save(path_base * ".png", fig; px_per_unit = 2)
end

# ── Helper: axis setup for data maps ────────────────────────────────────────

"""Create a standard data map figure with axis spanning the grid extent."""
function _data_map_figure(grid, title::String)
    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = title,
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)
    return fig, ax
end

"""Longitude/latitude ranges for image!() calls."""
function _grid_ranges(grid)
    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    return lons, lats
end

# ── Transport map (SVG+PNG) ─────────────────────────────────────────────────

"""
    export_transport_map(model, output_dir; osm_graph=nothing)

Transport network map: offset bus routes (colored, labeled) + stop markers
with names and ridership counts + land use overlay + geographic features.

Saved as SVG+PNG — SVG is needed for high-quality A3 printing.
"""
function export_transport_map(model, output_dir; osm_graph=nothing)
    grid = model.zone_grid
    transit = model.transit
    osm_g = osm_graph !== nothing ? osm_graph : model.osm_graph_drive

    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = "Transport Network — $(model.config.location_name)",
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # Geographic features: background (forests, water — full colored fills)
    draw_geo_features!(ax, model.map_features; layer=:background)

    # Land use overlay
    colors = compute_land_colors(grid)
    lons, lats = _grid_ranges(grid)
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], colors)

    # OSM basemap (road network)
    osmplot!(ax, osm_g)

    # Geographic features: midground (railways, waterways, stations, schools)
    draw_geo_features!(ax, model.map_features; layer=:midground)

    # Offset bus routes
    offset_coords = compute_offset_routes(transit.routes, osm_g)
    route_labels = String[]
    route_elements = Any[]

    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]

        if haskey(offset_coords, i) && length(offset_coords[i]) >= 2
            rlons = [c[1] for c in offset_coords[i]]
            rlats = [c[2] for c in offset_coords[i]]
            lines!(ax, rlons, rlats; color = color, linewidth = 4, alpha = 0.85)
        end

        label = isempty(route.name) ? "Route $(route.id)" : route.name
        push!(route_labels, label)
        push!(route_elements, LineElement(color = color, linewidth = 3))
    end

    # All stops with names + ridership count
    stops = all_unique_stops(transit)
    if !isempty(stops)
        # Compute ridership per stop for sizing
        stop_riders = Dict{Tuple{Float64,Float64}, Float64}()
        for s in stops
            metrics = compute_stop_metrics(model, s)
            stop_riders[(s.lat, s.lon)] = metrics.ridership_share
        end

        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        # Size markers by ridership: min 10px, scales with sqrt(ridership)
        sizes = [10.0 + sqrt(get(stop_riders, (s.lat, s.lon), 0.0)) * 3.0
                 for s in stops]
        scatter!(ax, slons, slats;
            color = :white, markersize = sizes, marker = :circle,
            strokecolor = :black, strokewidth = 2
        )
        # Labels: "Name (N riders)" for stops with ridership > 0
        for s in stops
            riders = round(Int, get(stop_riders, (s.lat, s.lon), 0.0))
            label = riders > 0 ? "$(s.name) ($riders)" : s.name
            text!(ax, s.lon, s.lat; text = label,
                fontsize = 8, color = :black,
                offset = (5, 5), align = (:left, :bottom))
        end
    end

    # Geographic features: foreground (place names, road labels)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    # Legend
    if !isempty(route_elements)
        Legend(fig[1, 2], route_elements, route_labels,
            "Bus Routes", framevisible = true, labelsize = 14)
    end

    path_base = joinpath(output_dir, "transport_map")
    _save_dual(path_base, fig)
    @info "Exported" svg="$(path_base).svg" png="$(path_base).png"
    return path_base * ".svg"
end

# ── Population density map (PNG-only) ───────────────────────────────────────

"""
    export_population_map(model, output_dir)

Gaussian-smoothed population density heatmap (YlOrRd colormap).
Gray for empty areas. Base layer provides roads, railways, place names.

No agent dots or stop circles — density heatmap is the data layer.
"""
function export_population_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Population Density — $(model.config.location_name)")

    # Gaussian-smoothed population matrix (σ=3 → 150m smoothing radius)
    pop_mat = build_data_matrix(grid, p -> Float64(p.population); smooth_σ=3.0)

    # Quantile normalization: clip at 95th percentile for better contrast
    nonzero = filter(x -> x > 0.01, vec(pop_mat))
    clip_max = isempty(nonzero) ? 1.0 : quantile(nonzero, 0.95)

    # Build RGBA matrix: YlOrRd for populated cells, light gray for empty
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(pop_mat)...)
    for i in eachindex(pop_mat)
        v = pop_mat[i]
        if v < 0.01
            color_mat[i] = RGBAf(0.92, 0.92, 0.92, 1.0)  # light gray
        else
            # Normalize to [0, 1] range, clipped at 95th percentile
            t = clamp(v / clip_max, 0.0, 1.0)
            # YlOrRd: yellow (0.0) → orange (0.5) → red (1.0)
            r = clamp(1.0, 0.0, 1.0)
            g = clamp(1.0 - 0.7t, 0.0, 1.0)
            b = clamp(0.2 - 0.2t, 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, b, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    # Base layer: roads, railways, place names for geographic context
    draw_base_layer!(ax, model.map_features; style=:data)

    # Manual colorbar: show the population scale
    # Use invisible heatmap for Colorbar reference
    cb_mat = [0.0 clip_max]
    cb_hm = image!(ax, [0.0..0.0], [0.0..0.0], cb_mat,
        colormap = :YlOrRd, visible = false)
    Colorbar(fig[1, 2], cb_hm, label = "Residents per cell (smoothed)")

    path_base = joinpath(output_dir, "population_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── Land value map (PNG-only) ───────────────────────────────────────────────

"""
    export_land_value_map(model, output_dir)

Log-scaled + Gaussian-smoothed land value heatmap (inferno colormap).
Log normalization prevents high-value outliers from washing out rural detail.
Small transit stop markers show value drivers.
"""
function export_land_value_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Land Value (PLN/m²) — $(model.config.location_name)")

    # Gaussian-smoothed land value (σ=2 → 100m, tighter for value gradients)
    val_mat = build_data_matrix(grid, p -> p.land_value; smooth_σ=2.0)

    # Log-scale normalization: log10(1 + val) to show rural variation
    log_mat = log10.(1.0 .+ val_mat)
    log_max = maximum(log_mat)
    log_max = log_max > 0 ? log_max : 1.0

    lons, lats = _grid_ranges(grid)
    # Render with inferno colormap directly (log-scaled values)
    hm = image!(ax, lons[1]..lons[end], lats[1]..lats[end], log_mat,
        colormap = :inferno)

    # Transit stops: small cyan diamonds showing value drivers
    stops = all_unique_stops(model.transit)
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color = :cyan, markersize = 6, marker = :diamond,
            strokecolor = :white, strokewidth = 0.5)
    end

    # Base layer for context
    draw_base_layer!(ax, model.map_features; style=:data)

    # Colorbar with real PLN/m² values
    # Show a few reference ticks on the log scale
    val_max = maximum(val_mat)
    ticks_vals = [0, 10, 50, 100, 500, 1000, 5000]
    valid_ticks = filter(v -> v <= val_max, ticks_vals)
    tick_positions = log10.(1.0 .+ Float64.(valid_ticks))
    tick_labels = string.(valid_ticks)
    Colorbar(fig[1, 2], hm, label = "PLN/m² (log scale)",
        ticks = (tick_positions, tick_labels))

    path_base = joinpath(output_dir, "land_value_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── Transit proximity map (PNG-only) ────────────────────────────────────────

"""
    export_transit_proximity_map(model, output_dir)

Distance to nearest transit stop: green (close, <200m) → yellow (500m)
→ red (1km+). Dark gray for cells >1.5 km from any stop.

Replaces the old single accessibility map (split into proximity + functional).
"""
function export_transit_proximity_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Distance to Nearest Transit Stop — $(model.config.location_name)")

    # Compute distance to nearest stop (meters) for each cell
    stops = all_unique_stops(model.transit)
    # Also include train stations from map features
    train_stations = [p for p in model.map_features.points
                      if p.feature_type == :train_station]

    dist_mat = build_data_matrix(grid, function(parcel)
        min_d = Inf
        # Check bus stops
        for s in stops
            d_m = UrbanGrowth.haversine_km(parcel.center_lat, parcel.center_lon,
                                            s.lat, s.lon) * 1000.0
            min_d = min(min_d, d_m)
        end
        # Check train stations
        for ts in train_stations
            d_m = UrbanGrowth.haversine_km(parcel.center_lat, parcel.center_lon,
                                            ts.lat, ts.lon) * 1000.0
            min_d = min(min_d, d_m)
        end
        return min_d == Inf ? 2000.0 : min_d  # 2km cap if no stops
    end; smooth_σ=4.0)

    # Convert to km for rendering
    dist_km = dist_mat ./ 1000.0

    # RGBA matrix: RdYlGn reversed — green (close) → red (far), dark gray (>1.5km)
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(dist_km)...)
    for i in eachindex(dist_km)
        d = dist_km[i]
        if d > 1.5
            color_mat[i] = RGBAf(0.3, 0.3, 0.3, 1.0)  # dark gray: beyond walking
        else
            # Map 0→1.5km to green→red
            t = clamp(d / 1.5, 0.0, 1.0)
            # Green (0) → Yellow (0.5) → Red (1.0)
            r = clamp(2t, 0.0, 1.0)
            g = clamp(2(1 - t), 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, 0.1, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    # Stop markers with names
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color = :white, markersize = 8, marker = :circle,
            strokecolor = :black, strokewidth = 1.5)
        for s in stops
            text!(ax, s.lon, s.lat; text = s.name,
                fontsize = 7, color = :black,
                offset = (4, 3), align = (:left, :bottom))
        end
    end
    # Train station markers
    for ts in train_stations
        scatter!(ax, [ts.lon], [ts.lat];
            color = :red, markersize = 8, marker = :rect,
            strokecolor = :darkred, strokewidth = 1)
        !isempty(ts.name) && text!(ax, ts.lon, ts.lat; text = ts.name,
            fontsize = 7, color = RGBAf(0.5, 0.1, 0.1, 0.8),
            offset = (5, 3), align = (:left, :bottom))
    end

    # Base layer for context (roads, place names)
    draw_base_layer!(ax, model.map_features; style=:data)

    # Legend: distance scale
    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.0, 1.0, 0.1, 0.85)),
         PolyElement(color = RGBAf(1.0, 1.0, 0.1, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.0, 0.1, 0.85)),
         PolyElement(color = RGBAf(0.3, 0.3, 0.3, 1.0))],
        ["< 200m", "~500m", "> 1 km", "> 1.5 km (no access)"],
        "Distance", framevisible = true, labelsize = 14)

    path_base = joinpath(output_dir, "transit_proximity_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── Functional accessibility map (PNG-only) ─────────────────────────────────

"""
    export_functional_accessibility_map(model, output_dir)

Weighted accessibility score combining transit coverage, proximity to
shops/supermarkets, schools, and healthcare. Red = poorly served,
green = all daily needs accessible.

Score = transit_score×0.4 + shop_proximity×0.3 + school_proximity×0.15
        + health_proximity×0.15
"""
function export_functional_accessibility_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Functional Accessibility — $(model.config.location_name)")

    # Pre-extract POI locations for proximity calculations
    schools = [(p.lat, p.lon) for p in model.map_features.points
               if p.feature_type in (:school, :kindergarten)]
    hospitals = [(p.lat, p.lon) for p in model.map_features.points
                 if p.feature_type == :hospital]
    supermarkets = [(p.lat, p.lon) for p in model.map_features.points
                    if p.feature_type == :supermarket]

    acc_mat = build_data_matrix(grid, function(parcel)
        # Only score inhabited cells (or cells with any land use)
        parcel.population > 0 || return NaN

        # Transit coverage (0-1, already computed by bus optimizer)
        transit = parcel.transit_score

        # Shop/supermarket proximity: 1.0 at 0km, 0.0 at 1km+
        # Check both shop-type cells AND supermarket POIs
        shop_d = Inf
        for sm in supermarkets
            d = UrbanGrowth.haversine_km(parcel.center_lat, parcel.center_lon,
                                          sm[1], sm[2])
            shop_d = min(shop_d, d)
        end
        # Also check if the cell itself has shops
        shop_frac = UrbanGrowth.fraction(parcel.land_mix, UrbanGrowth.SHOP)
        if shop_frac > 0.1
            shop_d = 0.0  # cell has shops
        end
        shop_prox = 1.0 - clamp(shop_d / 1.0, 0.0, 1.0)

        # School proximity: 1.0 at 0km, 0.0 at 2km+
        school_d = isempty(schools) ? 2.0 : minimum(
            UrbanGrowth.haversine_km(parcel.center_lat, parcel.center_lon, s[1], s[2])
            for s in schools)
        school_prox = 1.0 - clamp(school_d / 2.0, 0.0, 1.0)

        # Health proximity: 1.0 at 0km, 0.0 at 3km+
        health_d = isempty(hospitals) ? 3.0 : minimum(
            UrbanGrowth.haversine_km(parcel.center_lat, parcel.center_lon, h[1], h[2])
            for h in hospitals)
        health_prox = 1.0 - clamp(health_d / 3.0, 0.0, 1.0)

        return transit * 0.4 + shop_prox * 0.3 + school_prox * 0.15 + health_prox * 0.15
    end; smooth_σ=3.0)

    # RGBA matrix: RdYlGn — red (low) → green (high), dark gray for uninhabited
    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(acc_mat)...)
    for i in eachindex(acc_mat)
        v = acc_mat[i]
        if isnan(v)
            color_mat[i] = RGBAf(0.3, 0.3, 0.3, 1.0)  # dark gray: uninhabited
        else
            t = clamp(v, 0.0, 1.0)
            # Red (0) → Yellow (0.5) → Green (1.0)
            r = clamp(2(1 - t), 0.0, 1.0)
            g = clamp(2t, 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, 0.15, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    # Base layer for context
    draw_base_layer!(ax, model.map_features; style=:data)

    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 1.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(1.0, 0.0, 0.15, 0.85)),
         PolyElement(color = RGBAf(0.3, 0.3, 0.3, 1.0))],
        ["Good (transit + shops + schools + health)",
         "Moderate",
         "Poor (limited access)",
         "Uninhabited"],
        "Accessibility", framevisible = true, labelsize = 12)

    path_base = joinpath(output_dir, "functional_accessibility_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end

# ── Stop catchment map (PNG-only) ───────────────────────────────────────────

"""
    export_stop_catchment_map(model, output_dir)

Stop catchment overlap count + bus route lines + stops sized by ridership.
Blue gradient for overlap (0=gray, 1=light blue, 2=medium, 3+=dark blue).
"""
function export_stop_catchment_map(model, output_dir)
    grid = model.zone_grid
    fig, ax = _data_map_figure(grid,
        "Stop Catchment Coverage — $(model.config.location_name)")

    # Compute overlap count per cell (how many stops serve each cell within 500m)
    stops = all_unique_stops(model.transit)
    cell_size_m = grid.cell_size_m
    radius_cells = ceil(Int, 500.0 / cell_size_m)
    overlap = zeros(Int, grid.rows, grid.cols)

    for s in stops
        rc = UrbanGrowth.latlon_to_grid(grid, s.lat, s.lon)
        rc === nothing && continue
        sr, sc = rc
        for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
            r = sr + dr
            c = sc + dc
            (1 <= r <= grid.rows && 1 <= c <= grid.cols) || continue
            dist_m = sqrt(Float64(dr^2 + dc^2)) * cell_size_m
            dist_m <= 500.0 || continue
            overlap[r, c] += 1
        end
    end

    # Color by overlap: gray=0, light blue=1, medium=2, dark blue=3+
    lons, lats = _grid_ranges(grid)
    overlap_colors = Matrix{RGBAf}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        n = overlap[r, c]
        if n == 0
            overlap_colors[c, r] = RGBAf(0.85, 0.85, 0.85, 1.0)
        elseif n == 1
            overlap_colors[c, r] = RGBAf(0.55, 0.7, 0.9, 0.8)
        elseif n == 2
            overlap_colors[c, r] = RGBAf(0.3, 0.5, 0.85, 0.8)
        else
            overlap_colors[c, r] = RGBAf(0.1, 0.25, 0.65, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], overlap_colors)

    # Bus route lines (thinner than transport map, for context)
    transit = model.transit
    osm_g = model.osm_graph_drive
    offset_coords = compute_offset_routes(transit.routes, osm_g)
    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]
        if haskey(offset_coords, i) && length(offset_coords[i]) >= 2
            rlons = [c[1] for c in offset_coords[i]]
            rlats = [c[2] for c in offset_coords[i]]
            lines!(ax, rlons, rlats; color = color, linewidth = 2, alpha = 0.6)
        end
    end

    # Stops: sized by ridership, labeled with "Name (N)"
    if !isempty(stops)
        for s in stops
            metrics = compute_stop_metrics(model, s)
            riders = round(Int, metrics.ridership_share)
            msize = 6.0 + sqrt(max(0.0, metrics.ridership_share)) * 2.0
            scatter!(ax, [s.lon], [s.lat];
                color = :white, markersize = msize, marker = :circle,
                strokecolor = :black, strokewidth = 1.5)
            label = riders > 0 ? "$(s.name) ($riders)" : s.name
            text!(ax, s.lon, s.lat; text = label,
                fontsize = 7, color = :black,
                offset = (4, 3), align = (:left, :bottom))
        end
    end

    # Base layer for context
    draw_base_layer!(ax, model.map_features; style=:data)

    # Legend
    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.85, 0.85, 0.85, 1.0)),
         PolyElement(color = RGBAf(0.55, 0.7, 0.9, 0.8)),
         PolyElement(color = RGBAf(0.3, 0.5, 0.85, 0.8)),
         PolyElement(color = RGBAf(0.1, 0.25, 0.65, 0.85))],
        ["No coverage", "1 stop", "2 stops", "3+ stops"],
        "Catchment Overlap", framevisible = true, labelsize = 14)

    path_base = joinpath(output_dir, "stop_catchment_map")
    _save_png(path_base, fig)
    @info "Exported" png="$(path_base).png"
    return path_base * ".png"
end
