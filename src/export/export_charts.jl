"""
Time-series chart exports as individual SVGs.
Clean axes, proper labels, gridlines. ~800×500 px each.
"""

"""
    export_charts(model, output_dir)

Export all time-series charts as SVGs into `output_dir/charts/`.
"""
function export_charts(model, output_dir)
    charts_dir = joinpath(output_dir, "charts")
    mkpath(charts_dir)
    history = model.metrics_history
    steps_per_year = model.config.steps_per_year
    n = length(history[:population])
    n == 0 && return

    # X axis: years
    years = [(i / steps_per_year) for i in 1:n]

    _export_line_chart(charts_dir, "population_trend.svg",
        "Population Over Time", "Year", "Population",
        years, history[:population], :dodgerblue)

    _export_line_chart(charts_dir, "commute_trend.svg",
        "Average Commute Time", "Year", "Minutes",
        years, history[:avg_commute], :orangered)

    _export_line_chart(charts_dir, "satisfaction_trend.svg",
        "Average Resident Satisfaction", "Year", "Satisfaction (0–1)",
        years, history[:avg_satisfaction], :purple)

    _export_line_chart(charts_dir, "sprawl_trend.svg",
        "Sprawl Index", "Year", "Sprawl Index",
        years, history[:sprawl_index], :brown)

    _export_line_chart(charts_dir, "ridership_trend.svg",
        "Transit Ridership", "Year", "Daily Riders",
        years, history[:transit_ridership], :green3)

    # Mode split: stacked area chart
    _export_mode_split_chart(charts_dir, history, years)

    # Land use composition: stacked area
    _export_land_use_chart(charts_dir, history, years)

    @info "Charts exported" dir=charts_dir count=7
end

"""
    _export_line_chart(dir, filename, title, xlabel, ylabel, x, y, color)

Simple single-line time series chart.
"""
function _export_line_chart(dir, filename, title, xlabel, ylabel,
                            x::Vector{Float64}, y::Vector{Float64}, color::Symbol)
    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = title, titlesize = 18,
        xlabel = xlabel, ylabel = ylabel,
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
        xgridcolor = (:gray, 0.3), ygridcolor = (:gray, 0.3),
    )
    lines!(ax, x, y; color = color, linewidth = 2)

    path = joinpath(dir, filename)
    save(path, fig)
end

"""
    _export_mode_split_chart(dir, history, years)

Stacked area chart of commute mode split (car, bus, walk).
"""
function _export_mode_split_chart(dir, history, years)
    n = length(years)
    car = haskey(history, :mode_car) ? history[:mode_car] : zeros(n)
    bus = haskey(history, :mode_bus) ? history[:mode_bus] : zeros(n)
    walk = haskey(history, :mode_walk) ? history[:mode_walk] : zeros(n)

    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Commute Mode Split", titlesize = 18,
        xlabel = "Year", ylabel = "Number of Residents",
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
    )

    # Stacked bands: walk on bottom, bus in middle, car on top
    walk_top = walk
    bus_top = walk .+ bus
    car_top = walk .+ bus .+ car

    band!(ax, years, zeros(n), walk_top; color = (:green3, 0.6), label = "Walk")
    band!(ax, years, walk_top, bus_top; color = (:dodgerblue, 0.6), label = "Bus")
    band!(ax, years, bus_top, car_top; color = (:orangered, 0.6), label = "Car")

    axislegend(ax, position = :lt)

    path = joinpath(dir, "mode_split.svg")
    save(path, fig)
end

"""
    _export_land_use_chart(dir, history, years)

Stacked area chart of residential and commercial zone fractions over time.
"""
function _export_land_use_chart(dir, history, years)
    n = length(years)
    res = history[:residential_zones]
    shop = history[:commercial_zones]

    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Land Use Composition", titlesize = 18,
        xlabel = "Year", ylabel = "Fractional Cell Count",
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
    )

    res_top = res
    shop_top = res .+ shop
    band!(ax, years, zeros(n), res_top; color = (:gold, 0.6), label = "Residential")
    band!(ax, years, res_top, shop_top; color = (:red, 0.5), label = "Commercial")

    axislegend(ax, position = :lt)

    path = joinpath(dir, "land_use_composition.svg")
    save(path, fig)
end
