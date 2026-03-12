"""
Compose all visualization elements into an interactive dashboard.
Main entry point for the visual simulation.
"""

using GLMakie
using Agents
using UrbanGrowth

"""
    run_dashboard(model; speed=0.3)

Launch the interactive GLMakie dashboard:
- Left: OSM map with land use overlay, agents, bus routes
- Right: KPI panel with time-series
- Controls: play/pause button, speed slider
"""
function run_dashboard(model; speed::Float64=0.3)
    # Create base figure and map
    fig, ax = create_map_figure(model)

    # Land use overlay
    land_colors = setup_land_overlay!(ax, model)

    # Agent scatter plots
    res_lats, res_lons, biz_lats, biz_lons = setup_agent_observables(model)
    scatter!(ax, res_lons, res_lats;
        color = :dodgerblue, markersize = 4, alpha = 0.7,
        label = "Residents"
    )
    scatter!(ax, biz_lons, biz_lats;
        color = :orange, markersize = 7, marker = :diamond, alpha = 0.8,
        label = "Businesses"
    )

    # Metrics panel (right side)
    metrics_obs = setup_metrics_panel!(fig, model)

    # Controls
    controls = fig[4, 1:3] = GridLayout()
    is_playing = Observable(false)
    play_label = Observable("Play")

    play_btn = Button(controls[1, 1], label = play_label, width = 100)
    step_btn = Button(controls[1, 2], label = "Step", width = 80)
    Label(controls[1, 3], "Speed:", halign = :right)
    speed_slider = Slider(controls[1, 4], range = 0.05:0.05:2.0, startvalue = speed, width = 200)

    # Legend
    Legend(fig[4, 4:5],
        [MarkerElement(color = :dodgerblue, marker = :circle, markersize = 10),
         MarkerElement(color = :orange, marker = :diamond, markersize = 10),
         PolyElement(color = RGBAf(0.9, 0.8, 0.3, 0.5)),
         PolyElement(color = RGBAf(0.9, 0.3, 0.3, 0.5)),
         PolyElement(color = RGBAf(0.4, 0.7, 0.2, 0.5))],
        ["Residents", "Businesses", "Residential", "Commercial", "Farmland"],
        orientation = :horizontal, framevisible = false, labelsize = 11
    )

    # Step function: advance one step and update all visuals
    function do_step!()
        # Use Agents.jl step! which calls the registered agent_step!/model_step!
        Agents.step!(model, 1)

        # Update visuals
        update_agent_positions!(model, res_lats, res_lons, biz_lats, biz_lons)
        update_land_overlay!(land_colors, model.zone_grid)
        update_metrics_panel!(metrics_obs, model)

        # Redraw bus routes periodically
        if model.step_count % model.config.bus_reoptimize_interval == 0
            draw_bus_routes!(ax, model)
        end
    end

    # Button handlers
    on(play_btn.clicks) do _
        is_playing[] = !is_playing[]
        play_label[] = is_playing[] ? "Pause" : "Play"
    end

    on(step_btn.clicks) do _
        do_step!()
    end

    # Display first so we get a proper screen reference
    screen = display(fig)
    @info "Dashboard launched. Use Play/Pause or Step buttons to control simulation."

    # Animation loop — must start after display so isopen(screen) works.
    # Wrapped in try-catch to surface errors instead of silently dying.
    @async begin
        try
            while isopen(screen)
                if is_playing[]
                    do_step!()
                    sleep(speed_slider.value[])
                else
                    sleep(0.1)
                end
            end
        catch e
            @error "Animation loop error" exception=(e, catch_backtrace())
        end
    end

    return fig, screen
end
