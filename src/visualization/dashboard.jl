"""
Compose all visualization elements into an interactive dashboard.

Layout (1600 × 1000):
┌──────────────────────────────────────────┬──────┐
│                                          │ KPIs │
│              Map (85%)                   │      │
│                                          │ Mini │
│                                          │chart │
│                                          │ Stop │
│                                          │ Info │
├──────────────────────────────────────────┴──────┤
│ [Play] [Step] [Run100] [===Speed===]  Legend    │
└─────────────────────────────────────────────────┘
"""

using GLMakie
using Agents
using UrbanGrowth

"""
    run_dashboard(model; speed=0.3)

Launch the interactive GLMakie dashboard:
- Left (85%): OSM map with land use overlay, agents, bus routes
- Right (15%): Compact KPI sidebar with sparkline + stop info panel
- Bottom: Play/Pause, Step, Run 100, speed slider
"""
function run_dashboard(model; speed::Float64=0.3)
    # Create base figure and map (sets up 85/15 column layout)
    fig, ax = create_map_figure(model)

    # Geographic features: background layer (forests, water polygons — behind land overlay)
    draw_geo_features!(ax, model.map_features; layer=:background)

    # Land use overlay (RGBA blended from LandMix fractions)
    land_colors = setup_land_overlay!(ax, model)

    # Geographic features: midground layer (railways, waterways, stations, schools)
    draw_geo_features!(ax, model.map_features; layer=:midground)

    # Agent scatter plots
    res_lats, res_lons, biz_lats, biz_lons = setup_agent_observables(model)
    scatter!(ax, res_lons, res_lats;
        color = :dodgerblue, markersize = 3, alpha = 0.6
    )
    scatter!(ax, biz_lons, biz_lats;
        color = :orange, markersize = 6, marker = :diamond, alpha = 0.8
    )

    # Draw initial bus routes (with perpendicular offsets on shared segments)
    draw_bus_routes!(ax, model)

    # Geographic features: foreground layer (place names, road labels — on top)
    draw_geo_features!(ax, model.map_features; layer=:foreground)

    # Compact metrics sidebar (right column)
    metrics_obs, sidebar = setup_metrics_panel!(fig, model)

    # Stop inspector: clickable stops + info panel in sidebar row 4
    stop_info_layout = sidebar[4, 1] = GridLayout()
    stop_state = setup_stop_inspector!(fig, ax, model, stop_info_layout)

    # Controls bar (bottom row, spanning both columns)
    controls = fig[2, 1:2] = GridLayout()
    is_playing = Observable(false)
    play_label = Observable("Play")

    play_btn = Button(controls[1, 1], label = play_label, width = 80)
    step_btn = Button(controls[1, 2], label = "Step", width = 60)
    run100_btn = Button(controls[1, 3], label = "Run 100", width = 80)
    Label(controls[1, 4], "Speed:", halign = :right, fontsize = 11)
    speed_slider = Slider(controls[1, 5], range = 0.05:0.05:2.0,
                          startvalue = speed, width = 160)

    # Compact legend in control bar
    Legend(controls[1, 6],
        [MarkerElement(color = :dodgerblue, marker = :circle, markersize = 8),
         MarkerElement(color = :orange, marker = :diamond, markersize = 8),
         PolyElement(color = RGBAf(0.9, 0.8, 0.3, 0.6)),
         PolyElement(color = RGBAf(0.9, 0.3, 0.3, 0.6)),
         PolyElement(color = RGBAf(0.2, 0.8, 0.4, 0.6))],
        ["Residents", "Businesses", "Residential", "Shop", "Park"],
        orientation = :horizontal, framevisible = false, labelsize = 10,
        patchsize = (10, 10), padding = (5, 5, 0, 0)
    )

    # Sidebar gets a fixed narrow width; map takes all remaining space
    colsize!(fig.layout, 2, Fixed(170))
    rowsize!(fig.layout, 2, Fixed(40))

    # Step function: advance one step and update all visuals
    function do_step!()
        Agents.step!(model, 1)
        update_agent_positions!(model, res_lats, res_lons, biz_lats, biz_lons)
        update_land_overlay!(land_colors, model.zone_grid)
        update_metrics_panel!(metrics_obs, model)

        # Redraw bus routes periodically (after re-optimization)
        if model.step_count % model.config.bus_reoptimize_interval == 0
            draw_bus_routes!(ax, model)
            update_stop_inspector!(stop_state, model)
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

    # Run 100 steps asynchronously, yielding to UI every 10 steps.
    # Guard against re-entrant clicks — ignore if already running.
    is_running_batch = Ref(false)
    on(run100_btn.clicks) do _
        is_running_batch[] && return  # ignore if already in progress
        is_running_batch[] = true
        was_playing = is_playing[]
        is_playing[] = false  # pause auto-play during batch
        play_label[] = "Play"
        @async begin
            try
                for batch in 1:10
                    for _ in 1:10
                        do_step!()
                    end
                    yield()  # let Makie process events
                end
            finally
                is_running_batch[] = false
            end
        end
    end

    # Display with a descriptive window title
    screen = display(GLMakie.Screen(title = "$(model.config.location_name) Urban Growth ABM"), fig)
    @info "Dashboard launched. Use Play/Pause, Step, or Run 100 buttons."

    # Animation loop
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
