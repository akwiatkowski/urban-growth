"""
SVG+PNG map exports using CairoMakie. Each map is saved as both a zoomable
vector SVG and a retina-resolution PNG (2× pixel density).

These functions are included by `scripts/run_export.jl` (CairoMakie backend),
NOT by the main UrbanGrowth module (which is backend-agnostic).
"""

"""
    _save_dual(path_base, fig)

Save figure as both SVG and PNG. PNG uses px_per_unit=2 for retina displays.
"""
function _save_dual(path_base::String, fig)
    save(path_base * ".svg", fig)
    save(path_base * ".png", fig; px_per_unit = 2)
end

"""
    export_transport_map(model, output_dir; osm_graph=nothing)

Transport network map: offset bus routes (colored, labeled) + stop markers
with names + land use overlay + legend.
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

    # Geographic features: background (forests, water)
    draw_geo_features!(ax, model.map_features; layer=:background)

    # Land use overlay
    colors = compute_land_colors(grid)
    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], colors)

    # OSM basemap
    osmplot!(ax, osm_g)

    # Geographic features: midground (railways, waterways, stations)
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

    # All stops with names
    stops = all_unique_stops(transit)
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color = :white, markersize = 14, marker = :circle,
            strokecolor = :black, strokewidth = 2
        )
        # Labels for stops (offset slightly up-right)
        for s in stops
            text!(ax, s.lon, s.lat; text = s.name,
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

"""
    export_population_map(model, output_dir)

Population density heatmap (viridis) + transit stop coverage rings (500m dashed circles).
"""
function export_population_map(model, output_dir)
    grid = model.zone_grid

    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = "Population Density — $(model.config.location_name)",
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # Geographic features: background (forests, water)
    draw_geo_features!(ax, model.map_features; layer=:background)

    # Population density matrix (grid[r,c].population → Matrix for heatmap)
    pop_matrix = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        pop_matrix[c, r] = Float64(grid.parcels[r, c].population)
    end

    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    hm = image!(ax, lons[1]..lons[end], lats[1]..lats[end], pop_matrix,
        colormap = :viridis, alpha = 0.7)
    Colorbar(fig[1, 2], hm, label = "Population per cell")

    # Transit stop coverage rings (500m radius)
    transit = model.transit
    stops = all_unique_stops(transit)
    # 500m in degrees: Δlat ≈ 500/111320 ≈ 0.00449
    r_lat = 500.0 / 111_320.0
    r_lon = 500.0 / (111_320.0 * cosd(52.0))
    θ = range(0, 2π, length=60)

    for s in stops
        circle_lons = s.lon .+ r_lon .* cos.(θ)
        circle_lats = s.lat .+ r_lat .* sin.(θ)
        lines!(ax, circle_lons, circle_lats;
            color = :red, linewidth = 1.5, linestyle = :dash, alpha = 0.6)
    end

    # Agent dots (batched into single scatter for performance)
    agent_lons = Float64[]
    agent_lats = Float64[]
    for agent in allagents(model)
        agent isa Resident || continue
        lonlat = OSM.lonlat(agent.pos, model)
        push!(agent_lons, lonlat[1])
        push!(agent_lats, lonlat[2])
    end
    if !isempty(agent_lons)
        scatter!(ax, agent_lons, agent_lats;
            color = :dodgerblue, markersize = 2, alpha = 0.4)
    end

    # Geographic features: midground + foreground
    draw_geo_features!(ax, model.map_features; layer=:midground)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    path_base = joinpath(output_dir, "population_map")
    _save_dual(path_base, fig)
    @info "Exported" svg="$(path_base).svg" png="$(path_base).png"
    return path_base * ".svg"
end

"""
    export_land_value_map(model, output_dir)

Land value per cell heatmap + transit stops overlay.
"""
function export_land_value_map(model, output_dir)
    grid = model.zone_grid

    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = "Land Value (PLN/m²) — $(model.config.location_name)",
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # Geographic features: background (forests, water)
    draw_geo_features!(ax, model.map_features; layer=:background)

    val_matrix = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        val_matrix[c, r] = grid.parcels[r, c].land_value
    end

    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    hm = image!(ax, lons[1]..lons[end], lats[1]..lats[end], val_matrix,
        colormap = :inferno, alpha = 0.7)
    Colorbar(fig[1, 2], hm, label = "PLN/m²")

    # Transit stops
    stops = all_unique_stops(model.transit)
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color = :cyan, markersize = 10, marker = :diamond,
            strokecolor = :white, strokewidth = 1)
    end

    # Geographic features: midground + foreground
    draw_geo_features!(ax, model.map_features; layer=:midground)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    path_base = joinpath(output_dir, "land_value_map")
    _save_dual(path_base, fig)
    @info "Exported" svg="$(path_base).svg" png="$(path_base).png"
    return path_base * ".svg"
end

"""
    export_accessibility_map(model, output_dir)

Accessibility score per cell (transit_score) + population dots on underserved cells.
"""
function export_accessibility_map(model, output_dir)
    grid = model.zone_grid

    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = "Transit Accessibility — $(model.config.location_name)",
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # Geographic features: background (forests, water)
    draw_geo_features!(ax, model.map_features; layer=:background)

    acc_matrix = Matrix{Float64}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        acc_matrix[c, r] = grid.parcels[r, c].transit_score
    end

    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    hm = image!(ax, lons[1]..lons[end], lats[1]..lats[end], acc_matrix,
        colormap = :RdYlGn, alpha = 0.7)
    Colorbar(fig[1, 2], hm, label = "Transit score (0–1)")

    # Highlight underserved populated cells (transit_score < 0.1, population > 0)
    under_lons = Float64[]
    under_lats = Float64[]
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        if p.transit_score < 0.1 && p.population > 0
            push!(under_lons, p.center_lon)
            push!(under_lats, p.center_lat)
        end
    end
    if !isempty(under_lons)
        scatter!(ax, under_lons, under_lats;
            color = :red, markersize = 4, alpha = 0.5, marker = :circle)
    end

    # Geographic features: midground + foreground
    draw_geo_features!(ax, model.map_features; layer=:midground)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    path_base = joinpath(output_dir, "accessibility_map")
    _save_dual(path_base, fig)
    @info "Exported" svg="$(path_base).svg" png="$(path_base).png"
    return path_base * ".svg"
end

"""
    export_stop_catchment_map(model, output_dir)

500m catchment circles around each stop, colored by overlap count:
gray=none, blue=1, dark blue=3+.
"""
function export_stop_catchment_map(model, output_dir)
    grid = model.zone_grid

    fig = Figure(size = (3000, 3000), fontsize = 18)
    ax = Axis(fig[1, 1],
        title = "Stop Catchment Coverage — $(model.config.location_name)",
        titlesize = 24,
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # Geographic features: background (forests, water)
    draw_geo_features!(ax, model.map_features; layer=:background)

    # Land use base
    colors = compute_land_colors(grid)
    lons = range(grid.min_lon, grid.max_lon, length=grid.cols)
    lats = range(grid.min_lat, grid.max_lat, length=grid.rows)
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], colors)

    # Compute overlap count per cell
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
    overlap_colors = Matrix{RGBAf}(undef, grid.cols, grid.rows)
    for r in 1:grid.rows, c in 1:grid.cols
        n = overlap[r, c]
        if n == 0
            overlap_colors[c, r] = RGBAf(0.7, 0.7, 0.7, 0.3)
        elseif n == 1
            overlap_colors[c, r] = RGBAf(0.4, 0.6, 0.9, 0.5)
        elseif n == 2
            overlap_colors[c, r] = RGBAf(0.2, 0.4, 0.8, 0.5)
        else
            overlap_colors[c, r] = RGBAf(0.1, 0.2, 0.6, 0.6)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], overlap_colors)

    # Draw actual circles
    r_lat = 500.0 / 111_320.0
    r_lon = 500.0 / (111_320.0 * cosd(52.0))
    θ = range(0, 2π, length=60)
    for s in stops
        circle_lons = s.lon .+ r_lon .* cos.(θ)
        circle_lats = s.lat .+ r_lat .* sin.(θ)
        lines!(ax, circle_lons, circle_lats;
            color = :navy, linewidth = 1, alpha = 0.4)
    end

    # Geographic features: midground + foreground
    draw_geo_features!(ax, model.map_features; layer=:midground)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    # Legend
    Legend(fig[1, 2],
        [PolyElement(color = RGBAf(0.7, 0.7, 0.7, 0.5)),
         PolyElement(color = RGBAf(0.4, 0.6, 0.9, 0.7)),
         PolyElement(color = RGBAf(0.2, 0.4, 0.8, 0.7)),
         PolyElement(color = RGBAf(0.1, 0.2, 0.6, 0.8))],
        ["No coverage", "1 stop", "2 stops", "3+ stops"],
        "Catchment Overlap", framevisible = true, labelsize = 14)

    path_base = joinpath(output_dir, "stop_catchment_map")
    _save_dual(path_base, fig)
    @info "Exported" svg="$(path_base).svg" png="$(path_base).png"
    return path_base * ".svg"
end
