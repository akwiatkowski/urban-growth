"""
Agent decision-making: mode choice (car vs bus vs walk) and utility evaluation.
"""

"""
    choose_commute_mode!(model, agent::Resident)

Agent selects transport mode based on travel time comparison:
- Walk if distance < 1 km
- Bus if transit_score > 0.3 at both home and work, and bus time < car time * 1.3
  (agents tolerate up to 30% longer trip by bus due to lower cost)
- Car otherwise
"""
function choose_commute_mode!(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]

    d_km = haversine_km(home.center_lat, home.center_lon,
                        work.center_lat, work.center_lon)

    if d_km < 1.0
        agent.commute_mode = :walk
    elseif home.transit_score > 0.3 && work.transit_score > 0.3
        # Compare car vs bus time
        car_time = (d_km * 1.3 / 40.0) * 60.0
        bus_time = (d_km * 1.3 / 25.0) * 60.0
        # Agents accept bus if within 30% of car time (saves money)
        if bus_time < car_time * 1.3
            agent.commute_mode = :bus
        else
            agent.commute_mode = :car
        end
    else
        agent.commute_mode = :car
    end
end
