using Test
using UrbanGrowth

@testset "UrbanGrowth" begin
    @testset "Config" begin
        cfg = SimConfig()
        @test cfg.center_lat ≈ 52.4747
        @test cfg.center_lon ≈ 17.2872
        @test cfg.area_size_km == 10.0
        @test cfg.steps_per_year == 4
        @test cfg.total_steps == 80
        @test cfg.grid_cell_size_m == 50.0
    end

    @testset "Haversine" begin
        # Pobiedziska to Poznań center (~20 km)
        d = UrbanGrowth.haversine_km(52.4747, 17.2872, 52.4064, 16.9252)
        @test 20.0 < d < 30.0
    end

    @testset "Zone Grid Coordinate Conversion" begin
        grid = ZoneGrid(
            Matrix{LandParcel}(undef, 10, 10),
            10, 10,
            52.0, 53.0, 17.0, 18.0,
            50.0
        )
        # Center of grid
        rc = UrbanGrowth.latlon_to_grid(grid, 52.5, 17.5)
        @test rc !== nothing
        r, c = rc
        @test 1 <= r <= 10
        @test 1 <= c <= 10

        # Out of bounds
        @test UrbanGrowth.latlon_to_grid(grid, 51.0, 17.5) === nothing

        # Round-trip
        lat, lon = UrbanGrowth.grid_to_latlon(grid, 5, 5)
        @test 52.0 < lat < 53.0
        @test 17.0 < lon < 18.0
    end

    @testset "Land Use Enum (renamed)" begin
        @test FARMLAND isa LandUse
        @test RESIDENTIAL isa LandUse
        @test SHOP isa LandUse
        @test WORK isa LandUse
        @test PARK isa LandUse
        @test VACANT isa LandUse

        # Verify enum integer values (important for LandMix indexing)
        @test Int(FARMLAND) == 0
        @test Int(RESIDENTIAL) == 1
        @test Int(SHOP) == 2
        @test Int(WORK) == 3
        @test Int(PARK) == 4
        @test Int(VACANT) == 5
    end

    @testset "LandMix" begin
        # pure_mix: 100% of one type
        mix_res = pure_mix(RESIDENTIAL)
        @test mix_res == (0.0, 1.0, 0.0, 0.0, 0.0, 0.0)

        mix_farm = pure_mix(FARMLAND)
        @test mix_farm == (1.0, 0.0, 0.0, 0.0, 0.0, 0.0)

        # fraction: extract single land use fraction
        @test fraction(mix_res, RESIDENTIAL) == 1.0
        @test fraction(mix_res, FARMLAND) == 0.0
        @test fraction(mix_res, SHOP) == 0.0

        # dominant_use: find the top fraction
        @test dominant_use(mix_res) == RESIDENTIAL
        @test dominant_use(mix_farm) == FARMLAND

        # Mixed: 60% residential + 30% shop + 10% farmland
        mixed = (0.1, 0.6, 0.3, 0.0, 0.0, 0.0)
        @test dominant_use(mixed) == RESIDENTIAL
        @test fraction(mixed, RESIDENTIAL) ≈ 0.6
        @test fraction(mixed, SHOP) ≈ 0.3

        # has_use with threshold
        @test has_use(mixed, RESIDENTIAL) == true
        @test has_use(mixed, SHOP) == true
        @test has_use(mixed, FARMLAND) == true   # 0.1 >= 0.05
        @test has_use(mixed, WORK) == false       # 0.0 < 0.05
        @test has_use(mixed, FARMLAND; threshold=0.15) == false  # 0.1 < 0.15

        # EMPTY_MIX
        @test all(x -> x == 0.0, UrbanGrowth.EMPTY_MIX)
    end

    @testset "LandParcel with LandMix" begin
        # Constructor from LandUse creates a pure mix
        p = LandParcel(RESIDENTIAL, 52.0, 17.0)
        @test dominant_use(p) == RESIDENTIAL
        @test fraction(p.land_mix, RESIDENTIAL) == 1.0
        @test p.amenity_count == 0
        @test p.shop_count == 0
        @test p.building_count == 0
        @test p.building_area_m2 == 0.0

        # Constructor from LandMix directly
        mix = (0.0, 0.5, 0.5, 0.0, 0.0, 0.0)
        p2 = LandParcel(mix, 52.0, 17.0)
        @test fraction(p2.land_mix, RESIDENTIAL) ≈ 0.5
        @test fraction(p2.land_mix, SHOP) ≈ 0.5
    end

    @testset "TransitSystem" begin
        ts = TransitSystem()
        @test isempty(ts.routes)
        @test ts.total_ridership == 0.0
    end

    @testset "OD Matrix Helpers" begin
        # zone_idx_to_rowcol
        @test UrbanGrowth.zone_idx_to_rowcol(1, 10) == (1, 1)
        @test UrbanGrowth.zone_idx_to_rowcol(10, 10) == (1, 10)
        @test UrbanGrowth.zone_idx_to_rowcol(11, 10) == (2, 1)
    end

    @testset "Polygon Area (Shoelace)" begin
        using LightOSM: Node, GeoLocation

        # A ~100m × 100m square at lat 52°, lon 17°
        # 100 m in degrees: Δlat ≈ 100/111320 ≈ 0.000898°
        #                   Δlon ≈ 100/(111320*cos(52°)) ≈ 0.001459°
        dlat = 100.0 / 111_320.0
        dlon = 100.0 / (111_320.0 * cosd(52.0))
        lat0, lon0 = 52.0, 17.0

        nodes = [
            Node(1, GeoLocation(lat0,        lon0,        0.0), nothing),
            Node(2, GeoLocation(lat0 + dlat, lon0,        0.0), nothing),
            Node(3, GeoLocation(lat0 + dlat, lon0 + dlon, 0.0), nothing),
            Node(4, GeoLocation(lat0,        lon0 + dlon, 0.0), nothing),
        ]

        area = UrbanGrowth.polygon_area_m2(nodes)
        # Expect ~10,000 m² (100m × 100m), allow 1% tolerance
        @test 9_900.0 < area < 10_100.0

        # Degenerate cases
        @test UrbanGrowth.polygon_area_m2(nodes[1:1]) == 0.0
        @test UrbanGrowth.polygon_area_m2(nodes[1:2]) == 0.0
    end

    @testset "Classify Building (SHOP/WORK rename)" begin
        # Residential types
        @test UrbanGrowth.classify_building(Dict("building" => "house")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "apartments")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "yes")) == RESIDENTIAL

        # SHOP types (was COMMERCIAL)
        @test UrbanGrowth.classify_building(Dict("building" => "commercial")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "school")) == SHOP

        # WORK types (was INDUSTRIAL)
        @test UrbanGrowth.classify_building(Dict("building" => "warehouse")) == WORK
        @test UrbanGrowth.classify_building(Dict("building" => "factory")) == WORK

        # Amenity/shop tag priority
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "amenity" => "restaurant")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "shop" => "supermarket")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "leisure" => "park")) == PARK

        # Skip types
        @test UrbanGrowth.classify_building(Dict("building" => "garage")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "shed")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "ruins")) === nothing

        # No building tag (and no amenity/shop)
        @test UrbanGrowth.classify_building(Dict("amenity" => "bench")) === nothing

        # Amenity with non-habitable tags should still be skipped
        @test UrbanGrowth.classify_building(Dict("building" => "garage", "amenity" => "parking")) === nothing
    end

    @testset "Population Estimation (SHOP/WORK)" begin
        # 40 m²/person for residential, 20 m²/employee for SHOP, 50 m²/employee for WORK
        parcels = Matrix{LandParcel}(undef, 2, 2)
        for r in 1:2, c in 1:2
            parcels[r, c] = LandParcel(RESIDENTIAL, 52.0, 17.0)
        end
        grid = ZoneGrid(parcels, 2, 2, 51.9, 52.1, 16.9, 17.1, 50.0)

        stats = [UrbanGrowth.CellBuildingStats() for _ in 1:2, _ in 1:2]
        # Cell (1,1): 400 m² residential → 10 people
        stats[1, 1].area_by_type[RESIDENTIAL] = 400.0
        # Cell (1,2): 200 m² SHOP → 10 jobs
        stats[1, 2].area_by_type[SHOP] = 200.0
        # Cell (2,1): 500 m² WORK → 10 jobs
        stats[2, 1].area_by_type[WORK] = 500.0

        result = UrbanGrowth.populate_from_buildings!(grid, stats)
        @test grid.parcels[1, 1].population == 10
        @test grid.parcels[1, 2].jobs == 10
        @test grid.parcels[2, 1].jobs == 10
        @test result.population == 10
        @test result.jobs == 20
    end

    @testset "LandMix from Building Stats" begin
        # Test that assign_land_use_from_buildings! produces fractional mixes
        parcels = Matrix{LandParcel}(undef, 1, 1)
        parcels[1, 1] = LandParcel(FARMLAND, 52.4747, 17.2872)
        grid = ZoneGrid(parcels, 1, 1, 52.4, 52.5, 17.2, 17.4, 50.0)

        stats = [UrbanGrowth.CellBuildingStats() for _ in 1:1, _ in 1:1]
        # 600 m² residential + 400 m² SHOP → 60%/40% mix
        stats[1, 1].area_by_type[RESIDENTIAL] = 600.0
        stats[1, 1].area_by_type[SHOP] = 400.0
        stats[1, 1].count_by_type[RESIDENTIAL] = 3
        stats[1, 1].count_by_type[SHOP] = 2

        cfg = SimConfig()
        UrbanGrowth.assign_land_use_from_buildings!(grid, stats, cfg)

        mix = grid.parcels[1, 1].land_mix
        @test fraction(mix, RESIDENTIAL) ≈ 0.6
        @test fraction(mix, SHOP) ≈ 0.4
        @test dominant_use(mix) == RESIDENTIAL
        @test has_use(mix, SHOP) == true
        @test grid.parcels[1, 1].shop_count == 2
    end

    @testset "Grid Dimensions at 50m" begin
        cfg = SimConfig()
        @test cfg.grid_cell_size_m == 50.0

        # For 10 km area, expected ~200 cells per axis
        # Exact values depend on lat correction, but should be in [150, 250]
        lat_span_m = (10.0 / 111.32) * 111_320.0
        expected_rows = round(Int, lat_span_m / 50.0)
        @test 150 <= expected_rows <= 250
    end

    @testset "SUPER_ZONE_SIZE for 50m grid" begin
        # Should be 20 to keep ~1km super-zones (20 × 50m = 1000m)
        @test UrbanGrowth.SUPER_ZONE_SIZE == 20
    end

    @testset "SimConfig OSM Buildings Flag" begin
        cfg = SimConfig()
        @test cfg.use_osm_buildings == true
        cfg.use_osm_buildings = false
        @test cfg.use_osm_buildings == false
    end
end
