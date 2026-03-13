"""
Markdown report generation with tables and references to exported charts.
Optionally converts to PDF via pandoc+typst if available.
"""

using Dates
using UrbanGrowth: route_distance_km, all_unique_stops, compute_stop_metrics,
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
    println(io, "# Urban Growth Simulation Report: Pobiedziska")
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
    println(io, "| Bus Budget | $(Int(cfg.bus_budget)) PLN/year |")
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
    println(io, "![Satisfaction Trend](charts/satisfaction_trend.svg)")
    println(io)

    # Transit System Analysis
    println(io, "## Transit System Analysis")
    println(io)

    # Route Performance Table
    println(io, "### Route Performance")
    println(io)
    println(io, "| Route | Distance (km) | Frequency | Ridership | Cost/Trip (PLN) | ROI (riders/PLN) |")
    println(io, "|-------|---------------|-----------|-----------|-----------------|------------------|")
    for route in transit.routes
        route.active || continue
        dist = round(route_distance_km(route, osm_graph), digits=1)
        roi = route.cost_per_trip > 0 ? round(route.ridership / route.cost_per_trip, digits=1) : 0.0
        println(io, "| $(route.id) | $dist | $(round(route.frequency, digits=1)) | $(round(Int, route.ridership)) | $(round(route.cost_per_trip, digits=1)) | $roi |")
    end
    println(io)

    # Stop Analysis Table
    println(io, "### Stop Analysis")
    println(io)
    stops = all_unique_stops(transit)
    if !isempty(stops)
        println(io, "| Stop | Pop (500m) | Routes | Freq/Day | Ridership | Satisfaction | Land Value |")
        println(io, "|------|-----------|--------|----------|-----------|-------------|------------|")
        for s in stops
            m = compute_stop_metrics(model, s)
            println(io, "| $(m.name) | $(m.pop_500m) | $(length(m.routes_served)) | $(round(m.combined_freq, digits=1)) | $(round(Int, m.ridership_share)) | $(round(m.satisfaction_avg, digits=2)) | $(round(m.land_value_avg, digits=1)) |")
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
    println(io, "![Ridership Trend](charts/ridership_trend.svg)")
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
        bus = round(Int, history[:mode_bus][end])
        walk = round(Int, history[:mode_walk][end])
        total = car + bus + walk
        if total > 0
            println(io, "| Mode | Count | Share |")
            println(io, "|------|-------|-------|")
            println(io, "| Car | $car | $(round(car/total*100, digits=1))% |")
            println(io, "| Bus | $bus | $(round(bus/total*100, digits=1))% |")
            println(io, "| Walk | $walk | $(round(walk/total*100, digits=1))% |")
            println(io)
        end
    end
    println(io, "![Mode Split](charts/mode_split.svg)")
    println(io)
    println(io, "![Commute Trend](charts/commute_trend.svg)")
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
