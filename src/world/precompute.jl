"""
Pre-compute static spatial fields on LandParcels that don't change during simulation.
Called once after map features are loaded, before agents are placed.

Eliminates repeated haversine calls for:
- distance to town center (used in economics.jl, collectors.jl, place_businesses!)
- school proximity utility (used in compute_satisfaction, maybe_relocate!)
- train station access (used in choose_commute_mode!)
"""

"""
    precompute_static_fields!(grid::ZoneGrid, cfg::SimConfig, features::MapFeatures)

Fill `distance_to_center_km`, `school_proximity`, and `has_train_access` on every parcel.
O(cells × features) — runs once at init (~0.5s for 200×200 grid).
"""
function precompute_static_fields!(grid::ZoneGrid, cfg::SimConfig, features::MapFeatures)
    # Collect feature positions for vectorized inner loops
    school_lats = Float64[]
    school_lons = Float64[]
    train_lats = Float64[]
    train_lons = Float64[]

    for pf in features.points
        if pf.feature_type == :school || pf.feature_type == :kindergarten
            push!(school_lats, pf.lat)
            push!(school_lons, pf.lon)
        elseif pf.feature_type == :train_station
            push!(train_lats, pf.lat)
            push!(train_lons, pf.lon)
        end
    end

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]

        # Distance to center (km)
        parcel.distance_to_center_km = haversine_km(
            parcel.center_lat, parcel.center_lon,
            cfg.center_lat, cfg.center_lon)

        # School proximity: 1 - clamp(d_min / school_max_km, 0, 1)
        d_min_school = cfg.school_max_km
        for i in eachindex(school_lats)
            d = haversine_km(parcel.center_lat, parcel.center_lon,
                             school_lats[i], school_lons[i])
            d < d_min_school && (d_min_school = d)
        end
        parcel.school_proximity = 1.0 - clamp(d_min_school / cfg.school_max_km, 0.0, 1.0)

        # Train access: any station within train_access_km
        parcel.has_train_access = false
        for i in eachindex(train_lats)
            d = haversine_km(parcel.center_lat, parcel.center_lon,
                             train_lats[i], train_lons[i])
            if d <= cfg.train_access_km
                parcel.has_train_access = true
                break
            end
        end
    end

    @info "Static fields precomputed" schools=length(school_lats) stations=length(train_lats)
end
