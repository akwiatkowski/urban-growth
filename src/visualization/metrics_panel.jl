"""
Side panel with KPI gauges and time-series mini charts.
Displays population, commute times, ridership, sprawl index, and satisfaction.
"""

using GLMakie
using UrbanGrowth

"""
    setup_metrics_panel!(fig, model) -> Dict{Symbol, Observable}

Create the right-side metrics panel with KPI displays and time-series axes.
Returns a dict of Observables for dynamic updates.
"""
function setup_metrics_panel!(fig, model)
    obs = Dict{Symbol, Any}()

    # Current step / year display
    obs[:step_label] = Observable("Step: 0 | Year: 0.0")
    Label(fig[0, 4:5], obs[:step_label], fontsize = 16, halign = :center)

    # KPI gauges row
    kpi_grid = fig[1, 4:5] = GridLayout()

    obs[:pop_label] = Observable("Population\n$(model.config.initial_residents)")
    obs[:commute_label] = Observable("Avg Commute\n0.0 min")
    obs[:ridership_label] = Observable("Bus Riders\n0")
    obs[:satisfaction_label] = Observable("Satisfaction\n0.50")

    Label(kpi_grid[1, 1], obs[:pop_label], fontsize = 13, halign = :center,
          color = :dodgerblue)
    Label(kpi_grid[1, 2], obs[:commute_label], fontsize = 13, halign = :center,
          color = :orangered)
    Label(kpi_grid[2, 1], obs[:ridership_label], fontsize = 13, halign = :center,
          color = :green3)
    Label(kpi_grid[2, 2], obs[:satisfaction_label], fontsize = 13, halign = :center,
          color = :purple)

    # Time-series charts
    # Population chart
    ax_pop = Axis(fig[2, 4:5], title = "Population", xlabel = "Step",
                  ylabel = "Count", height = 150, width = 350)
    obs[:pop_line] = Observable(Point2f[])
    lines!(ax_pop, obs[:pop_line], color = :dodgerblue, linewidth = 2)

    # Commute + Satisfaction chart
    ax_cs = Axis(fig[3, 4:5], title = "Commute & Satisfaction", xlabel = "Step",
                 height = 150, width = 350)
    obs[:commute_line] = Observable(Point2f[])
    obs[:sat_line] = Observable(Point2f[])
    lines!(ax_cs, obs[:commute_line], color = :orangered, linewidth = 2, label = "Commute (min)")
    lines!(ax_cs, obs[:sat_line], color = :purple, linewidth = 2, label = "Satisfaction")
    axislegend(ax_cs, position = :lt, framevisible = false, labelsize = 10)

    return obs
end

"""
    update_metrics_panel!(obs, model)

Update all KPI labels and time-series data from the model's metrics history.
"""
function update_metrics_panel!(obs, model)
    history = model.metrics_history
    step = model.step_count
    year = step / model.config.steps_per_year

    obs[:step_label][] = "Step: $step | Year: $(round(year, digits=1))"

    if !isempty(history[:population])
        pop = round(Int, history[:population][end])
        obs[:pop_label][] = "Population\n$pop"
    end

    if !isempty(history[:avg_commute])
        ct = round(history[:avg_commute][end], digits=1)
        obs[:commute_label][] = "Avg Commute\n$ct min"
    end

    if !isempty(history[:transit_ridership])
        rid = round(Int, history[:transit_ridership][end])
        obs[:ridership_label][] = "Bus Riders\n$rid"
    end

    if !isempty(history[:avg_satisfaction])
        sat = round(history[:avg_satisfaction][end], digits=2)
        obs[:satisfaction_label][] = "Satisfaction\n$sat"
    end

    # Update time-series
    n = length(history[:population])
    if n > 0
        obs[:pop_line][] = [Point2f(i, history[:population][i]) for i in 1:n]
    end
    if n > 0
        obs[:commute_line][] = [Point2f(i, history[:avg_commute][i]) for i in 1:n]
        obs[:sat_line][] = [Point2f(i, history[:avg_satisfaction][i] * 60) for i in 1:n]
    end
end
