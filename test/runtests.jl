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
end
