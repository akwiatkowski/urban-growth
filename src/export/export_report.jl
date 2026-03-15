"""
Markdown report generation with tables and references to exported charts.
Optionally converts to PDF via pandoc+typst if available.
"""

using Dates
using UrbanGrowth: route_distance_km, daily_trips, all_unique_stops, compute_stop_metrics,
                   fraction, RESIDENTIAL, SHOP, WORK, PARK, FARMLAND

"""
    export_report(model, output_dir)

Generate `report.md` — a human-readable summary of simulation results
with tables, metrics, and references to SVG charts.
"""
function export_report(model, output_dir)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history
    osm_graph = model.osm_graph_drive
    n = length(history[:population])

    io = IOBuffer()

    # Header
    println(io, "# Urban Growth Simulation Report: $(cfg.location_name)")
    println(io)
    println(io, "*Generated: $(Dates.format(now(), "yyyy-mm-dd HH:MM:SS"))*")
    println(io)

    # Simulation Parameters
    println(io, "## Simulation Parameters")
    println(io)
    println(io, "| Parameter | Value |")
    println(io, "|-----------|-------|")
    println(io, "| Center | $(cfg.center_lat)°N, $(cfg.center_lon)°E |")
    println(io, "| Area | $(cfg.area_size_km) × $(cfg.area_size_km) km |")
    println(io, "| Grid | $(grid.rows) × $(grid.cols) cells ($(grid.cell_size_m)m) |")
    println(io, "| Steps | $(model.step_count) ($(round(model.step_count / cfg.steps_per_year, digits=1)) years) |")
    println(io, "| Bus Budget | $(round(Int, cfg.bus_budget)) PLN/year |")
    println(io, "| Initial Population | $(cfg.initial_residents) agents |")
    println(io)

    # Key Performance Indicators
    println(io, "## Key Performance Indicators")
    println(io)
    if n > 0
        pop_start = round(Int, history[:population][1])
        pop_end = round(Int, history[:population][end])
        growth_pct = pop_start > 0 ? round((pop_end - pop_start) / pop_start * 100, digits=1) : 0.0
        growth_sign = growth_pct >= 0 ? "+" : ""

        println(io, "| KPI | Start | End | Change |")
        println(io, "|-----|-------|-----|--------|")
        println(io, "| Population | $(pop_start) | $(pop_end) | $(growth_sign)$(growth_pct)% |")
        println(io, "| Avg Commute | $(round(history[:avg_commute][1], digits=1)) min | $(round(history[:avg_commute][end], digits=1)) min | — |")
        println(io, "| Satisfaction | $(round(history[:avg_satisfaction][1], digits=2)) | $(round(history[:avg_satisfaction][end], digits=2)) | — |")
        println(io, "| Sprawl Index | $(round(history[:sprawl_index][1], digits=3)) | $(round(history[:sprawl_index][end], digits=3)) | — |")
        println(io, "| Transit Ridership | $(round(Int, history[:transit_ridership][1])) | $(round(Int, history[:transit_ridership][end])) | — |")
        println(io)
    end

    # Population & Growth Trends
    println(io, "## Population & Growth Trends")
    println(io)
    println(io, "![Population Trend](charts/population_trend.svg)")
    println(io)
    println(io, "![Population Density Map](population_map.png)")
    println(io)
    println(io, "![Satisfaction Trend](charts/satisfaction_trend.svg)")
    println(io)

    # Transit System Analysis
    println(io, "## Transit System Analysis")
    println(io)

    # Route Performance Table
    println(io, "### Route Performance")
    println(io)
    println(io, "| Route | Name | Type | Distance (km) | Peak (trips/hr) | Off-Peak | Daily Trips | Ridership | Cost/Trip (PLN) | ROI |")
    println(io, "|-------|------|------|---------------|-----------------|----------|-------------|-----------|-----------------|-----|")
    for route in transit.routes
        route.active || continue
        dist = round(route_distance_km(route, osm_graph), digits=1)
        roi = route.cost_per_trip > 0 ? round(route.ridership / route.cost_per_trip, digits=1) : 0.0
        rname = isempty(route.name) ? "—" : route.name
        rtype = String(route.route_type)
        dt = round(daily_trips(route, cfg), digits=1)
        fp = round(route.peak_frequency, digits=1)
        fo = round(route.offpeak_frequency, digits=1)
        println(io, "| $(route.id) | $rname | $rtype | $dist | $fp | $fo | $dt | $(round(Int, route.ridership)) | $(round(route.cost_per_trip, digits=1)) | $roi |")
    end
    println(io)

    # Stop Analysis Table
    println(io, "### Stop Analysis")
    println(io)
    stops = all_unique_stops(transit)
    if !isempty(stops)
        println(io, "| Stop | Pop (shed) | Routes | Freq/Day | Boardings | Alightings | Satisfaction | Land Value |")
        println(io, "|------|-----------|--------|----------|-----------|------------|-------------|------------|")
        for s in stops
            m = compute_stop_metrics(model, s)
            println(io, "| $(m.name) | $(m.pop_500m) | $(length(m.routes_served)) | $(round(m.combined_freq, digits=1)) | $(round(Int, m.boardings)) | $(round(Int, m.alightings)) | $(round(m.satisfaction_avg, digits=2)) | $(round(m.land_value_avg, digits=1)) |")
        end
        println(io)
    end

    # Transit Coverage
    total_cells = grid.rows * grid.cols
    covered = count(grid.parcels[r, c].transit_score > 0.1
                    for r in 1:grid.rows, c in 1:grid.cols)
    println(io, "### Transit Coverage")
    println(io)
    println(io, "- Cells with transit access: $covered / $total_cells ($(round(covered / total_cells * 100, digits=1))%)")
    println(io, "- System coverage fraction: $(round(transit.coverage_fraction * 100, digits=1))%")
    println(io)
    # Transit Access Distribution — population by distance to nearest stop
    _write_transit_access_table(io, model)

    println(io, "![Transit Access](charts/transit_access_histogram.svg)")
    println(io)
    println(io, "![Ridership Trend](charts/ridership_trend.svg)")
    println(io)
    println(io, "![Transport Network](transport_map.png)")
    println(io)
    println(io, "![Transit Proximity](transit_proximity_map.png)")
    println(io)
    println(io, "![Functional Accessibility](functional_accessibility_map.png)")
    println(io)
    println(io, "![Stop Catchment](stop_catchment_map.png)")
    println(io)

    # Land Use Changes
    println(io, "## Land Use Changes")
    println(io)
    println(io, "![Land Use Composition](charts/land_use_composition.svg)")
    println(io)

    # Sprawl Analysis
    println(io, "## Sprawl Analysis")
    println(io)
    rings = [(0.0, 1.0, "Core"), (1.0, 2.0, "Inner"), (2.0, 3.0, "Suburban"), (3.0, 5.0, "Rural")]
    println(io, "| Ring | Distance | Population | Density (per cell) | Transit Coverage |")
    println(io, "|------|----------|------------|-------------------|-----------------|")
    for (r_min, r_max, label) in rings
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
        density = ring_cells > 0 ? round(ring_pop / ring_cells, digits=2) : 0.0
        coverage = ring_cells > 0 ? round(ring_transit / ring_cells * 100, digits=1) : 0.0
        println(io, "| $label | $(r_min)–$(r_max) km | $ring_pop | $density | $(coverage)% |")
    end
    println(io)
    println(io, "![Sprawl Trend](charts/sprawl_trend.svg)")
    println(io)

    # Commute Patterns
    println(io, "## Commute Patterns")
    println(io)
    if n > 0 && haskey(history, :mode_car)
        car = round(Int, history[:mode_car][end])
        train = round(Int, haskey(history, :mode_train) ? history[:mode_train][end] : 0.0)
        bus = round(Int, history[:mode_bus][end])
        cycle = round(Int, haskey(history, :mode_cycle) ? history[:mode_cycle][end] : 0.0)
        walk = round(Int, history[:mode_walk][end])
        total = car + train + bus + cycle + walk
        if total > 0
            println(io, "| Mode | Count | Share |")
            println(io, "|------|-------|-------|")
            println(io, "| Car | $car | $(round(car/total*100, digits=1))% |")
            println(io, "| Train | $train | $(round(train/total*100, digits=1))% |")
            println(io, "| Bus | $bus | $(round(bus/total*100, digits=1))% |")
            println(io, "| Cycle | $cycle | $(round(cycle/total*100, digits=1))% |")
            println(io, "| Walk | $walk | $(round(walk/total*100, digits=1))% |")
            println(io)
        end
    end
    println(io, "![Mode Split](charts/mode_split.svg)")
    println(io)
    println(io, "![Commute Trend](charts/commute_trend.svg)")
    println(io)
    println(io, "![Transit Competitiveness](transit_comparison_map.png)")
    println(io)

    # Energy Analysis
    println(io, "## Energy Analysis")
    println(io)
    if n > 0 && haskey(history, :energy_total)
        e_total = round(history[:energy_total][end], digits=1)
        e_per_cap = round(history[:energy_per_capita][end], digits=3)
        e_car_val = round(history[:energy_car][end], digits=1)
        e_transit = round(history[:energy_transit][end], digits=1)
        e_active = round(history[:energy_active][end], digits=1)

        # CO2 equivalent: Polish grid 2023 emission factor ~0.623 kg CO2/kWh (URE data)
        co2_factor = 0.623  # kg CO2 per kWh
        co2_total = round(e_total * co2_factor, digits=1)
        pop_end = round(Int, history[:population][end])
        co2_per_cap = pop_end > 0 ? round(co2_total / pop_end, digits=3) : 0.0

        e_bus_val = round(haskey(history, :energy_bus) ? history[:energy_bus][end] : 0.0, digits=1)
        e_train_val = round(haskey(history, :energy_train) ? history[:energy_train][end] : 0.0, digits=1)
        e_cycle_val = round(haskey(history, :energy_cycle) ? history[:energy_cycle][end] : 0.0, digits=2)
        e_walk_val = round(haskey(history, :energy_walk) ? history[:energy_walk][end] : 0.0, digits=2)

        println(io, "### Per-Mode Energy (Final Step)")
        println(io)
        println(io, "| Mode | kWh (step) | kWh/capita | kWh/pass-km |")
        println(io, "|------|-----------|------------|-------------|")
        println(io, "| Car (EV) | $e_car_val | $(pop_end > 0 ? round(e_car_val / pop_end, digits=3) : 0.0) | $(cfg.energy_car) |")
        println(io, "| Bus (electric) | $e_bus_val | $(pop_end > 0 ? round(e_bus_val / pop_end, digits=3) : 0.0) | $(cfg.energy_bus) |")
        println(io, "| Train (regional) | $e_train_val | $(pop_end > 0 ? round(e_train_val / pop_end, digits=3) : 0.0) | $(cfg.energy_train) |")
        println(io, "| Cycle (e-bike) | $e_cycle_val | — | $(cfg.energy_cycle) |")
        println(io, "| Walk | $e_walk_val | — | $(cfg.energy_walk) |")
        println(io)

        println(io, "### CO₂ Equivalent")
        println(io)
        println(io, "- Grid emission factor: $(co2_factor) kg CO₂/kWh (URE Poland 2023)")
        println(io, "- Total CO₂ (final step): $(co2_total) kg")
        println(io, "- CO₂ per capita: $(co2_per_cap) kg/step")
        println(io, "- Energy per capita: $(e_per_cap) kWh/step")
        println(io)
    end
    println(io, "![Energy Trend](charts/energy_trend.svg)")
    println(io)
    println(io, "![Energy Intensity](energy_intensity_map.png)")
    println(io)
    println(io, "![Land Value Map](land_value_map.png)")
    println(io)
    println(io, "![Satisfaction Map](satisfaction_map.png)")
    println(io)
    println(io, "![Land Use Change](land_use_change_map.png)")
    println(io)

    # Transit ROI Ranking
    println(io, "## Transit ROI Ranking")
    println(io)
    active_routes = [r for r in transit.routes if r.active]
    sort!(active_routes, by = r -> r.cost_per_trip > 0 ? -r.ridership / r.cost_per_trip : 0.0)
    println(io, "| Rank | Route | Ridership/PLN | Ridership | Cost/Trip |")
    println(io, "|------|-------|---------------|-----------|-----------|")
    for (rank, route) in enumerate(active_routes)
        roi = route.cost_per_trip > 0 ? round(route.ridership / route.cost_per_trip, digits=1) : 0.0
        println(io, "| $rank | $(route.id) | $roi | $(round(Int, route.ridership)) | $(round(route.cost_per_trip, digits=1)) PLN |")
    end
    println(io)

    # Write report
    report_path = joinpath(output_dir, "report.md")
    open(report_path, "w") do f
        write(f, String(take!(io)))
    end
    @info "Exported" file=report_path

    # Try PDF conversion via pandoc+typst (optional)
    pdf_path = joinpath(output_dir, "report.pdf")
    try
        run(Cmd(`pandoc $report_path -o $pdf_path --pdf-engine=typst`,
                dir=output_dir))
        @info "PDF generated" file=pdf_path
    catch
        @info "PDF conversion skipped (pandoc/typst not available)"
    end

    return report_path
end

"""
    _write_transit_access_table(io, model)

Write a markdown table showing population distribution by distance to the nearest
public transport stop (bus or train station). The last row shows people beyond 2km
from any stop ("not covered by public transport").
"""
function _write_transit_access_table(io, model)
    grid = model.zone_grid
    transit = model.transit
    features = model.map_features

    # Collect bus stop and train station positions
    bus_coords = Tuple{Float64, Float64}[]
    for route in transit.routes
        route.active || continue
        for s in route.stops
            push!(bus_coords, (s.lat, s.lon))
        end
    end
    train_coords = Tuple{Float64, Float64}[]
    for pf in features.points
        pf.feature_type == :train_station || continue
        push!(train_coords, (pf.lat, pf.lon))
    end

    # Distance bins (meters)
    bin_edges = [0.0, 200.0, 500.0, 1000.0, 2000.0, Inf]
    bin_labels = ["0–200m", "200–500m", "500–1km", "1–2km", ">2km (not covered)"]

    bus_pop = zeros(Int, 5)
    train_pop = zeros(Int, 5)
    any_pop = zeros(Int, 5)
    total_pop = 0

    for r in 1:grid.rows, c in 1:grid.cols
        pop = grid.parcels[r, c].population
        pop == 0 && continue
        total_pop += pop

        lat = grid.parcels[r, c].center_lat
        lon = grid.parcels[r, c].center_lon

        d_bus = Inf
        for (blat, blon) in bus_coords
            d = UrbanGrowth.haversine_km(lat, lon, blat, blon) * 1000.0
            d < d_bus && (d_bus = d)
        end
        d_train = Inf
        for (tlat, tlon) in train_coords
            d = UrbanGrowth.haversine_km(lat, lon, tlat, tlon) * 1000.0
            d < d_train && (d_train = d)
        end
        d_any = min(d_bus, d_train)

        for i in 1:5
            bin_edges[i] <= d_bus < bin_edges[i + 1] && (bus_pop[i] += pop; break)
        end
        for i in 1:5
            bin_edges[i] <= d_train < bin_edges[i + 1] && (train_pop[i] += pop; break)
        end
        for i in 1:5
            bin_edges[i] <= d_any < bin_edges[i + 1] && (any_pop[i] += pop; break)
        end
    end

    println(io, "### Transit Access Distribution")
    println(io)
    println(io, "Population by walking distance to nearest public transport stop:")
    println(io)
    println(io, "| Distance | Bus | Train | Any (nearest) | % of Total |")
    println(io, "|----------|-----|-------|---------------|------------|")
    for i in 1:5
        pct = total_pop > 0 ? round(any_pop[i] / total_pop * 100, digits=1) : 0.0
        println(io, "| $(bin_labels[i]) | $(bus_pop[i]) | $(train_pop[i]) | $(any_pop[i]) | $(pct)% |")
    end
    # Summary: covered vs uncovered
    covered = sum(any_pop[1:4])
    uncovered = any_pop[5]
    cov_pct = total_pop > 0 ? round(covered / total_pop * 100, digits=1) : 0.0
    println(io, "| **Total covered (<2km)** | — | — | **$covered** | **$(cov_pct)%** |")
    println(io, "| **Not covered (>2km)** | — | — | **$uncovered** | **$(total_pop > 0 ? round(uncovered / total_pop * 100, digits=1) : 0.0)%** |")
    println(io)
end
