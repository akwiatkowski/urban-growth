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
            200.0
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

    @testset "Land Use Enum" begin
        @test FARMLAND isa LandUse
        @test RESIDENTIAL isa LandUse
        @test COMMERCIAL isa LandUse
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

    @testset "Classify Building" begin
        # Residential types
        @test UrbanGrowth.classify_building(Dict("building" => "house")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "apartments")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "yes")) == RESIDENTIAL

        # Commercial types
        @test UrbanGrowth.classify_building(Dict("building" => "commercial")) == COMMERCIAL
        @test UrbanGrowth.classify_building(Dict("building" => "school")) == COMMERCIAL

        # Industrial types
        @test UrbanGrowth.classify_building(Dict("building" => "warehouse")) == INDUSTRIAL
        @test UrbanGrowth.classify_building(Dict("building" => "factory")) == INDUSTRIAL

        # Skip types
        @test UrbanGrowth.classify_building(Dict("building" => "garage")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "shed")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "ruins")) === nothing

        # No building tag
        @test UrbanGrowth.classify_building(Dict("amenity" => "bench")) === nothing
    end

    @testset "Population Estimation" begin
        # 40 m²/person for residential, 20 m²/employee for commercial
        # Create a minimal grid to test populate_from_buildings!
        parcels = Matrix{LandParcel}(undef, 2, 2)
        for r in 1:2, c in 1:2
            parcels[r, c] = LandParcel(RESIDENTIAL, 52.0, 17.0)
        end
        grid = ZoneGrid(parcels, 2, 2, 51.9, 52.1, 16.9, 17.1, 200.0)

        stats = [UrbanGrowth.CellBuildingStats() for _ in 1:2, _ in 1:2]
        # Cell (1,1): 400 m² residential → 10 people
        stats[1, 1].area_by_type[RESIDENTIAL] = 400.0
        # Cell (1,2): 200 m² commercial → 10 jobs
        stats[1, 2].area_by_type[COMMERCIAL] = 200.0
        # Cell (2,1): 500 m² industrial → 10 jobs
        stats[2, 1].area_by_type[INDUSTRIAL] = 500.0

        result = UrbanGrowth.populate_from_buildings!(grid, stats)
        @test grid.parcels[1, 1].population == 10
        @test grid.parcels[1, 2].jobs == 10
        @test grid.parcels[2, 1].jobs == 10
        @test result.population == 10
        @test result.jobs == 20
    end

    @testset "LandParcel Building Fields" begin
        p = LandParcel(RESIDENTIAL, 52.0, 17.0)
        @test p.building_count == 0
        @test p.building_area_m2 == 0.0
    end

    @testset "SimConfig OSM Buildings Flag" begin
        cfg = SimConfig()
        @test cfg.use_osm_buildings == true
        cfg.use_osm_buildings = false
        @test cfg.use_osm_buildings == false
    end
end
