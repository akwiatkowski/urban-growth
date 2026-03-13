"""
Land value model: distance-decay from center + transit premium + agglomeration.

V = V_base * (1 + k_center / (1 + d_center)) * (1 + α_transit * transit_score) * (1 + α_pop * pop_density_normalized)

Sources:
- Transit premium α_transit ≈ 0.15–0.25: Debrezion et al. (2007), DOI:10.1007/s11146-007-9032-z
- Agglomeration α_pop ≈ 0.10: Combes et al. (2012), Econometrica 80(5), pp. 2077–2115
- Base land values calibrated to Pobiedziska area (~5 PLN/m² farmland, ~50 PLN/m² town center)
"""

"""
    update_land_values!(grid::ZoneGrid, cfg::SimConfig)

Recompute land values for all parcels using the distance-decay + transit + agglomeration model.
Land use multiplier is computed as a weighted blend of per-type multipliers based on LandMix fractions.
"""
function update_land_values!(grid::ZoneGrid, cfg::SimConfig)
    # Find max neighborhood population for normalization
    max_pop = max(1, maximum(p.nearby_population for p in grid.parcels))

    # Per-type land value multipliers:
    # SHOP land worth more per m² (retail/office premium)
    # WORK land slightly below average (industrial discount)
    # PARK has low market value but high amenity value
    # FARMLAND, RESIDENTIAL, VACANT are baseline
    type_multipliers = (1.0, 1.0, 1.5, 0.8, 0.3, 1.0)
    # Indices:        FARM  RES   SHOP  WORK  PARK  VACANT

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]

        # Distance to town center in km (pre-computed in Phase 12C)
        d_center = parcel.distance_to_center_km

        # Normalized population from pre-computed neighborhood stats (Phase 12D)
        pop_normalized = parcel.nearby_population / max_pop

        # Land value formula
        centrality = 1.0 + cfg.k_center / (1.0 + d_center)
        transit = 1.0 + cfg.alpha_transit * parcel.transit_score
        agglomeration = 1.0 + cfg.alpha_pop * pop_normalized

        # Weighted land use multiplier from LandMix fractions
        # use_mult = Σ fraction_i × multiplier_i
        mix = parcel.land_mix
        use_mult = sum(mix[i] * type_multipliers[i] for i in 1:6)

        parcel.land_value = cfg.v_base * centrality * transit * agglomeration * use_mult
    end
end
