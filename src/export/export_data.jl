"""
JSON export of simulation results — structured data for further analysis.

Phase 14F adds rich route data (per-stop ridership, walking shed stats),
optimizer diagnostics, walking shed summary, transit graph summary,
and expanded config section for reproducibility.
"""

using JSON
using Dates
using UrbanGrowth: route_distance_km, all_unique_stops, compute_stop_metrics,
                   fraction, RESIDENTIAL, SHOP, WORK, PARK, FARMLAND

"""
    export_json(model, output_dir)

Export complete simulation data as `simulation_data.json`.

Structure:
- metadata: timestamp, steps, years, config, grid_size, bounds
- metrics_history: all time series
- final_state: summary statistics at final step
- transit: system totals + per-route details (with per-stop ridership + walking shed stats)
- per_stop_analysis: metrics for each unique stop
- grid_summary: land use fractions, developed fraction, transit coverage
- ring_analysis: concentric rings (0-1km, 1-2km, 2-3km, 3-5km)
- optimizer: diagnostics from the route optimizer (Phase 14F)
- walking_sheds: per-stop walk distance statistics (Phase 14F)
- transit_graph: connectivity and transfer data (Phase 14F)
"""
function export_json(model, output_dir)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history
    osm_graph = model.osm_graph_drive
    sheds = model.walking_sheds

    # Metadata — expanded config section (Phase 14F F5)
    metadata = Dict(
        "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS"),
        "steps" => model.step_count,
        "years" => model.step_count / cfg.steps_per_year,
        "grid_size" => [grid.rows, grid.cols],
        "cell_size_m" => grid.cell_size_m,
        "bounds" => Dict(
            "min_lat" => grid.min_lat, "max_lat" => grid.max_lat,
            "min_lon" => grid.min_lon, "max_lon" => grid.max_lon,
        ),
        "config" => Dict(
            "location_key" => cfg.location_key,
            "location_name" => cfg.location_name,
            "center_lat" => cfg.center_lat, "center_lon" => cfg.center_lon,
            "area_size_km" => cfg.area_size_km,
            "bus_budget" => cfg.bus_budget,
            "initial_residents" => cfg.initial_residents,
            "initial_businesses" => cfg.initial_businesses,
            # Phase 14F F5: transport/optimizer parameters for reproducibility
            "transport" => Dict(
                "bus_budget_pln" => cfg.bus_budget,
                "peak_hours" => cfg.peak_hours,
                "offpeak_hours" => cfg.offpeak_hours,
                "bus_f_min_peak" => cfg.bus_f_min_peak,
                "bus_f_max_peak" => cfg.bus_f_max_peak,
                "bus_f_min_offpeak" => cfg.bus_f_min_offpeak,
                "bus_f_max_offpeak" => cfg.bus_f_max_offpeak,
                "bus_cost_per_trip_km" => cfg.bus_cost_per_trip_km,
                "bus_ride_speed_kmh" => cfg.bus_ride_speed_kmh,
                "walk_speed_kmh" => cfg.walk_speed_kmh,
                "walk_max_min" => cfg.walk_max_min,
                "cycle_speed_kmh" => cfg.cycle_speed_kmh,
                "cycle_max_min" => cfg.cycle_max_min,
                "car_speed_kmh" => cfg.car_speed_kmh,
                "vot_pln_per_min" => cfg.vot_pln_per_min,
                "ivt_multiplier_transit" => cfg.ivt_multiplier_transit,
                "transfer_penalty_min" => cfg.transfer_penalty_min,
                "transfer_walk_max_m" => cfg.transfer_walk_max_m,
                "ridership_blend_alpha_min" => cfg.ridership_blend_alpha_min,
                "ridership_blend_decay" => cfg.ridership_blend_decay,
                "transfer_coverage_discount" => cfg.transfer_coverage_discount,
                "demand_freq_weight" => cfg.demand_freq_weight,
                "bus_budget_dynamic" => cfg.bus_budget_dynamic,
                "bus_budget_base" => cfg.bus_budget_base,
                "bus_budget_per_capita" => cfg.bus_budget_per_capita,
                "bus_budget_per_passenger" => cfg.bus_budget_per_passenger,
                "mode_stability_threshold" => cfg.mode_stability_threshold,
            ),
        ),
    )

    # Metrics history: convert to simple arrays
    metrics = Dict{String, Any}()
    for (key, vals) in history
        metrics[string(key)] = vals
    end

    # Final state
    n_steps = length(history[:population])
    final_state = Dict(
        "population" => n_steps > 0 ? history[:population][end] : 0.0,
        "jobs" => sum(grid.parcels[r, c].jobs for r in 1:grid.rows, c in 1:grid.cols),
        "mode_split" => Dict(
            "car" => n_steps > 0 && haskey(history, :mode_car) ? history[:mode_car][end] : 0.0,
            "train" => n_steps > 0 && haskey(history, :mode_train) ? history[:mode_train][end] : 0.0,
            "bus" => n_steps > 0 && haskey(history, :mode_bus) ? history[:mode_bus][end] : 0.0,
            "cycle" => n_steps > 0 && haskey(history, :mode_cycle) ? history[:mode_cycle][end] : 0.0,
            "walk" => n_steps > 0 && haskey(history, :mode_walk) ? history[:mode_walk][end] : 0.0,
        ),
        "avg_satisfaction" => n_steps > 0 ? history[:avg_satisfaction][end] : 0.0,
        "sprawl_index" => n_steps > 0 ? history[:sprawl_index][end] : 0.0,
        "demographics" => Dict(
            "young_professional" => n_steps > 0 && haskey(history, :demo_young_professional) ? history[:demo_young_professional][end] : 0.0,
            "family" => n_steps > 0 && haskey(history, :demo_family) ? history[:demo_family][end] : 0.0,
            "couple" => n_steps > 0 && haskey(history, :demo_couple) ? history[:demo_couple][end] : 0.0,
            "retiree" => n_steps > 0 && haskey(history, :demo_retiree) ? history[:demo_retiree][end] : 0.0,
        ),
        "municipal" => Dict(
            "revenue" => n_steps > 0 && haskey(history, :municipal_revenue) ? history[:municipal_revenue][end] : 0.0,
            "property_tax" => n_steps > 0 && haskey(history, :municipal_property_tax) ? history[:municipal_property_tax][end] : 0.0,
            "income_tax" => n_steps > 0 && haskey(history, :municipal_income_tax) ? history[:municipal_income_tax][end] : 0.0,
            "transit_budget" => n_steps > 0 && haskey(history, :transit_budget_computed) ? history[:transit_budget_computed][end] : 0.0,
        ),
    )

    # Transit details — Phase 14F F1: rich route data with per-stop ridership + walking shed stats
    route_data = []
    for route in transit.routes
        dist_km = route_distance_km(route, osm_graph)
        dt = route.peak_frequency * cfg.peak_hours + route.offpeak_frequency * cfg.offpeak_hours

        # Per-stop data with walking shed statistics
        stop_data = []
        for s in route.stops
            shed_info = Dict{String, Any}()
            if haskey(sheds, s.node_id)
                shed_cells = sheds[s.node_id]
                if !isempty(shed_cells)
                    dists_m = [d * 1000.0 for (_, d) in shed_cells]
                    shed_pop = sum(grid.parcels[rc...].population for (rc, _) in shed_cells; init=0)
                    shed_info = Dict(
                        "cells_reachable" => length(shed_cells),
                        "population_within" => shed_pop,
                        "avg_walk_distance_m" => round(sum(dists_m) / length(dists_m), digits=0),
                        "max_walk_distance_m" => round(maximum(dists_m), digits=0),
                    )
                end
            end

            push!(stop_data, Dict(
                "name" => s.name,
                "lat" => s.lat, "lon" => s.lon,
                "node_id" => s.node_id,
                "daily_boardings" => round(s.export_boardings, digits=1),
                "daily_alightings" => round(s.export_alightings, digits=1),
                "walking_shed" => shed_info,
            ))
        end

        push!(route_data, Dict(
            "id" => route.id,
            "name" => route.name,
            "route_type" => string(route.route_type),
            "active" => route.active,
            "distance_km" => round(dist_km, digits=2),
            "frequency" => Dict(
                "daily_trips" => round(dt, digits=1),
                "peak_per_hour" => round(route.peak_frequency, digits=2),
                "offpeak_per_hour" => round(route.offpeak_frequency, digits=2),
            ),
            "cost_per_trip_pln" => round(route.cost_per_trip, digits=1),
            "coverage" => Dict(
                "population" => round(route.ridership, digits=0),
                "observed_ridership" => round(route.observed_ridership, digits=1),
            ),
            "stops" => stop_data,
        ))
    end

    transit_data = Dict(
        "system_totals" => Dict(
            "ridership" => transit.total_ridership,
            "cost" => transit.total_cost,
            "coverage_fraction" => transit.coverage_fraction,
        ),
        "routes" => route_data,
    )

    # Per-stop analysis
    stops = all_unique_stops(transit)
    stop_analysis = []
    for s in stops
        m = compute_stop_metrics(model, s)
        push!(stop_analysis, Dict(
            "name" => m.name,
            "lat" => m.lat, "lon" => m.lon,
            "routes_served" => length(m.routes_served),
            "combined_freq" => round(m.combined_freq, digits=1),
            "pop_500m" => m.pop_500m,
            "ridership_share" => round(m.ridership_share, digits=1),
            "satisfaction_avg" => round(m.satisfaction_avg, digits=3),
            "land_value_avg" => round(m.land_value_avg, digits=1),
        ))
    end

    # Grid summary
    total_cells = grid.rows * grid.cols
    res_frac = sum(fraction(grid.parcels[r, c].land_mix, RESIDENTIAL)
                   for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    shop_frac = sum(fraction(grid.parcels[r, c].land_mix, SHOP)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    work_frac = sum(fraction(grid.parcels[r, c].land_mix, WORK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    park_frac = sum(fraction(grid.parcels[r, c].land_mix, PARK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    farm_frac = sum(fraction(grid.parcels[r, c].land_mix, FARMLAND)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    developed = sum(fraction(grid.parcels[r, c].land_mix, RESIDENTIAL) +
                    fraction(grid.parcels[r, c].land_mix, SHOP) +
                    fraction(grid.parcels[r, c].land_mix, WORK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    transit_covered = count(grid.parcels[r, c].transit_score > 0.1
                           for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    grid_summary = Dict(
        "land_use_fractions" => Dict(
            "residential" => round(res_frac, digits=4),
            "commercial" => round(shop_frac, digits=4),
            "industrial" => round(work_frac, digits=4),
            "park" => round(park_frac, digits=4),
            "farmland" => round(farm_frac, digits=4),
        ),
        "developed_fraction" => round(developed, digits=4),
        "transit_covered_fraction" => round(transit_covered, digits=4),
    )

    # Ring analysis: concentric rings from center
    rings = [(0.0, 1.0), (1.0, 2.0), (2.0, 3.0), (3.0, 5.0)]
    ring_data = []
    for (r_min, r_max) in rings
        ring_pop = 0
        ring_cells = 0
        ring_transit = 0
        for r in 1:grid.rows, c in 1:grid.cols
            p = grid.parcels[r, c]
            d = UrbanGrowth.haversine_km(p.center_lat, p.center_lon,
                                         cfg.center_lat, cfg.center_lon)
            if r_min <= d < r_max
                ring_pop += p.population
                ring_cells += 1
                if p.transit_score > 0.1
                    ring_transit += 1
                end
            end
        end
        density = ring_cells > 0 ? ring_pop / ring_cells : 0.0
        coverage = ring_cells > 0 ? ring_transit / ring_cells : 0.0
        push!(ring_data, Dict(
            "range_km" => "$(r_min)-$(r_max)",
            "population" => ring_pop,
            "cells" => ring_cells,
            "density_per_cell" => round(density, digits=2),
            "transit_coverage" => round(coverage, digits=3),
        ))
    end

    # ── Phase 14F F2: Optimizer diagnostics ─────────────────────────────
    optimizer_data = Dict(
        "optimization_count" => transit.optimization_count,
        "ridership_blend_alpha" => max(cfg.ridership_blend_alpha_min,
            1.0 - cfg.ridership_blend_decay * max(0, transit.optimization_count - 1)),
    )

    # ── Phase 14F F3: Walking shed summary ──────────────────────────────
    walking_shed_data = _build_walking_shed_summary(sheds, grid)

    # ── Phase 14F F4: Transit graph summary ─────────────────────────────
    transit_graph_data = _build_transit_graph_summary(model)

    # Assemble full JSON
    data = Dict(
        "metadata" => metadata,
        "metrics_history" => metrics,
        "final_state" => final_state,
        "transit" => transit_data,
        "per_stop_analysis" => stop_analysis,
        "grid_summary" => grid_summary,
        "ring_analysis" => ring_data,
        "optimizer" => optimizer_data,
        "walking_sheds" => walking_shed_data,
        "transit_graph" => transit_graph_data,
    )

    path = joinpath(output_dir, "simulation_data.json")
    open(path, "w") do io
        JSON.print(io, data, 2)  # pretty-print with 2-space indent
    end
    @info "Exported" file=path
    return path
end

"""Build walking shed summary statistics for JSON export (Phase 14F F3)."""
function _build_walking_shed_summary(sheds::Dict, grid)
    isempty(sheds) && return Dict("bus_stops" => 0, "train_stations" => 0)

    bus_count = count(k -> k > 0, keys(sheds))
    train_count = count(k -> k < 0, keys(sheds))

    # Collect all unique cells with their min walk distance
    all_cells = Dict{Tuple{Int,Int}, Float64}()
    for (_, cells) in sheds
        for (cell, dist) in cells
            if !haskey(all_cells, cell) || dist < all_cells[cell]
                all_cells[cell] = dist
            end
        end
    end

    total_cells_covered = length(all_cells)
    if total_cells_covered == 0
        return Dict("bus_stops" => bus_count, "train_stations" => train_count,
                     "total_cells_covered" => 0)
    end

    all_dists_m = [d * 1000.0 for (_, d) in all_cells]
    avg_dist = sum(all_dists_m) / length(all_dists_m)

    # Coverage by distance band
    within_200 = Dict{Tuple{Int,Int}, Float64}()
    band_200_400 = Dict{Tuple{Int,Int}, Float64}()
    band_400_500 = Dict{Tuple{Int,Int}, Float64}()
    for (cell, dist) in all_cells
        d_m = dist * 1000.0
        if d_m <= 200.0
            within_200[cell] = dist
        elseif d_m <= 400.0
            band_200_400[cell] = dist
        else
            band_400_500[cell] = dist
        end
    end

    _band_stats(cells, grid) = begin
        pop = sum(grid.parcels[rc...].population for (rc, _) in cells; init=0)
        Dict("cells" => length(cells), "population" => pop)
    end

    return Dict(
        "bus_stops" => bus_count,
        "train_stations" => train_count,
        "total_cells_covered" => total_cells_covered,
        "avg_walk_distance_m" => round(avg_dist, digits=0),
        "coverage_by_distance" => Dict(
            "within_200m" => _band_stats(within_200, grid),
            "200m_to_400m" => _band_stats(band_200_400, grid),
            "400m_to_500m" => _band_stats(band_400_500, grid),
        ),
    )
end

"""Build transit graph summary for JSON export (Phase 14F F4)."""
function _build_transit_graph_summary(model)
    tg = model.transit_graph
    isempty(tg.stop_ids) && return Dict("stops" => 0)

    n = length(tg.stop_ids)
    same_route_edges = 0
    transfer_edges = 0
    transfer_walk_dists = Float64[]

    for i in 1:n
        for (j, time_min, route_id) in tg.adj[i]
            j > i || continue  # count each edge once (undirected)
            if route_id == 0
                transfer_edges += 1
                # Walk time = transfer_time - penalty → walk_dist = walk_time * speed
                walk_time = time_min - model.config.transfer_penalty_min
                walk_m = max(0.0, walk_time / 60.0 * model.config.walk_speed_kmh * 1000.0)
                push!(transfer_walk_dists, walk_m)
            else
                same_route_edges += 1
            end
        end
    end

    avg_transfer_walk = isempty(transfer_walk_dists) ? 0.0 :
        sum(transfer_walk_dists) / length(transfer_walk_dists)

    # Build transfer pairs
    transfer_pairs = []
    osm_nodes = model.osm_graph_drive.nodes
    for i in 1:n
        for (j, time_min, route_id) in tg.adj[i]
            j > i || continue
            route_id == 0 || continue

            nid_i = tg.stop_ids[i]
            nid_j = tg.stop_ids[j]

            # Find stop names from active routes
            name_i = string(nid_i)
            name_j = string(nid_j)
            connected_routes = Int[]
            for route in model.transit.routes
                route.active || continue
                has_i = any(s.node_id == nid_i for s in route.stops)
                has_j = any(s.node_id == nid_j for s in route.stops)
                if has_i || has_j
                    push!(connected_routes, route.id)
                end
                has_i && (name_i = first(s.name for s in route.stops if s.node_id == nid_i))
                has_j && (name_j = first(s.name for s in route.stops if s.node_id == nid_j))
            end

            walk_time = time_min - model.config.transfer_penalty_min
            walk_m = max(0.0, walk_time / 60.0 * model.config.walk_speed_kmh * 1000.0)

            push!(transfer_pairs, Dict(
                "from_stop" => name_i,
                "to_stop" => name_j,
                "walk_distance_m" => round(walk_m, digits=0),
                "routes_connected" => unique(connected_routes),
            ))
        end
    end

    return Dict(
        "stops" => n,
        "same_route_edges" => same_route_edges,
        "transfer_edges" => transfer_edges,
        "avg_transfer_walk_m" => round(avg_transfer_walk, digits=0),
        "transfer_pairs" => transfer_pairs,
    )
end
