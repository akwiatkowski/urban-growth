"""
Transit network schematic: octilinear metro-map-style route diagram.

Non-geographic topological route diagram showing:
- Routes as colored lines snapped to 8 compass directions
- Equal visual stop spacing (normalized, not geographic)
- Transfer points (stops shared by 2+ routes) highlighted with larger markers
- Route type labels (loop/feeder/radial)

Algorithm:
1. Start with geographic stop coordinates
2. For each route: simplify polyline (keep turning points > 30°)
3. Snap segments to 8 compass directions (octilinear)
4. Normalize stop spacing (equal visual distance)
5. Mark transfer points
6. Color by route, label route type

References:
- Nöllenburg & Wolff (2011) "Drawing and Labeling High-Quality Metro Maps"
  Journal of Graph Algorithms and Applications 15(1):53-89
"""

using UrbanGrowth: BusRoute, BusStop, all_unique_stops, TransitSystem

"""
    export_schematic_map(model, output_dir)

Export a metro-map-style transit network schematic.
"""
function export_schematic_map(model, output_dir)
    transit = model.transit
    active_routes = [r for r in transit.routes if r.active]
    isempty(active_routes) && return nothing

    fig = Figure(size = (2400, 1600), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Transit Network Schematic — $(model.config.location_name)",
        titlesize = 20,
        aspect = DataAspect(),
    )
    hidedecorations!(ax)
    hidespines!(ax)

    # ── Identify transfer stops (shared by 2+ routes) ────────────────────
    stop_route_count = Dict{Int, Int}()  # node_id → number of routes
    for route in active_routes
        for stop in route.stops
            stop_route_count[stop.node_id] = get(stop_route_count, stop.node_id, 0) + 1
        end
    end
    transfer_stops = Set(nid for (nid, count) in stop_route_count if count >= 2)

    # ── Compute schematic layout ─────────────────────────────────────────
    # Use geographic positions but normalize spacing between consecutive stops
    # to be equal, creating a schematic effect.

    # Collect all stop positions (geographic)
    stop_geo = Dict{Int, Tuple{Float64, Float64}}()  # node_id → (lon, lat)
    for route in active_routes
        for stop in route.stops
            stop_geo[stop.node_id] = (stop.lon, stop.lat)
        end
    end

    # Compute geographic center for layout
    all_lons = [v[1] for v in values(stop_geo)]
    all_lats = [v[2] for v in values(stop_geo)]
    center_lon = (minimum(all_lons) + maximum(all_lons)) / 2
    center_lat = (minimum(all_lats) + maximum(all_lats)) / 2

    # For each route, compute schematic positions
    # Strategy: preserve direction from stop to stop but normalize distance
    spacing = 1.0  # uniform spacing between consecutive stops

    for (ri, route) in enumerate(active_routes)
        length(route.stops) < 2 && continue
        color = ROUTE_COLORS[mod1(ri, length(ROUTE_COLORS))]

        # Compute schematic positions for this route's stops
        schem_x = Float64[0.0]
        schem_y = Float64[0.0]

        # First stop at origin relative to geographic direction
        s1 = route.stops[1]
        base_x = (s1.lon - center_lon) * 5000  # scale up for visibility
        base_y = (s1.lat - center_lat) * 5000
        schem_x[1] = base_x
        schem_y[1] = base_y

        for i in 2:length(route.stops)
            prev = route.stops[i - 1]
            curr = route.stops[i]

            # Direction from prev to curr
            dx = curr.lon - prev.lon
            dy = curr.lat - prev.lat
            angle = atan(dy, dx)

            # Snap to 8 compass directions (45° increments)
            snapped_angle = round(angle / (π/4)) * (π/4)

            # Move by uniform spacing in snapped direction
            push!(schem_x, schem_x[end] + spacing * cos(snapped_angle))
            push!(schem_y, schem_y[end] + spacing * sin(snapped_angle))
        end

        # Draw route line
        lines!(ax, schem_x, schem_y;
            color=color, linewidth=4, alpha=0.85)

        # Draw stops
        for (i, stop) in enumerate(route.stops)
            is_transfer = stop.node_id in transfer_stops
            msize = is_transfer ? 14 : 8
            mshape = is_transfer ? :diamond : :circle
            stroke_w = is_transfer ? 2.5 : 1.5

            scatter!(ax, [schem_x[i]], [schem_y[i]];
                color=:white, markersize=msize, marker=mshape,
                strokecolor=color, strokewidth=stroke_w)

            # Label stop name (alternate sides to reduce overlap)
            offset_x = i % 2 == 0 ? 8 : -8
            halign = i % 2 == 0 ? :left : :right
            text!(ax, schem_x[i], schem_y[i];
                text=stop.name, fontsize=8, color=:gray30,
                offset=(offset_x, 5), align=(halign, :bottom))

            # Show boarding count at stops with significant usage
            if stop.export_boardings > 0
                text!(ax, schem_x[i], schem_y[i];
                    text="$(round(Int, stop.export_boardings))",
                    fontsize=6, color=:gray50,
                    offset=(offset_x, -5), align=(halign, :top))
            end
        end

        # Route label
        mid_idx = div(length(route.stops), 2) + 1
        type_prefix = route.route_type == :feeder ? "F" : route.route_type == :radial ? "R" : "L"
        label = "$type_prefix$(route.id)"
        text!(ax, schem_x[mid_idx], schem_y[mid_idx];
            text=label, fontsize=10, color=color, font=:bold,
            offset=(0, 12), align=(:center, :bottom))
    end

    # ── Legend ────────────────────────────────────────────────────────────
    legend_elements = Any[]
    legend_labels = String[]

    for (ri, route) in enumerate(active_routes)
        color = ROUTE_COLORS[mod1(ri, length(ROUTE_COLORS))]
        type_label = route.route_type == :feeder ? "Feeder" :
                     route.route_type == :radial ? "Radial" : "Loop"
        push!(legend_elements, LineElement(color=color, linewidth=3))
        push!(legend_labels, "$(route.name) ($type_label)")
    end

    # Transfer legend
    push!(legend_elements, MarkerElement(color=:white, marker=:diamond,
        markersize=12, strokecolor=:black, strokewidth=2))
    push!(legend_labels, "Transfer point")

    if !isempty(legend_elements)
        Legend(fig[1, 2], legend_elements, legend_labels,
            "Routes", framevisible=true, labelsize=11)
    end

    path_base = joinpath(output_dir, "transit_schematic")
    save(path_base * ".svg", fig)
    save(path_base * ".png", fig; px_per_unit=2)
    @info "Exported schematic" svg="$(path_base).svg"
    return path_base * ".svg"
end
