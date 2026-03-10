# create_climate_data.jl
# Generates SYNTHETIC climate data for initial testing.
# For real data, use download_noaa_climate.py instead.
# Run: julia --project=. scripts/create_climate_data.jl

using DataFrames
using CSV
using Dates

println("Creating sample climate data...")

dates = Date(2024, 6, 1):Day(1):Date(2024, 8, 31)

stations = [
    ("GHCND:USW00014739", "Boston Logan Airport", 42.3656, -71.0096),
    ("GHCND:USW00094746", "Worcester Regional", 42.2673, -71.8757),
    ("GHCND:USW00014765", "Hanscom Field", 42.4639, -71.2895),
    ("GHCND:USW00054767", "New Bedford", 41.6761, -70.9572),
    ("GHCND:USW00094701", "Springfield", 42.0986, -72.6826)
]

climate_data = DataFrame()

for (station_id, station_name, lat, lon) in stations
    for date in dates
        tmax = 75 + rand() * 20
        tmin = 55 + rand() * 15

        push!(climate_data, (
            date = date,
            station_id = station_id,
            station_name = station_name,
            latitude = lat,
            longitude = lon,
            tmax = tmax,
            tmin = tmin,
            tavg = (tmax + tmin) / 2,
            heat_index = tmax + (tmax - 75) * 0.3,
            precip = rand() < 0.3 ? rand() * 2.0 : 0.0,
            heat_wave = tmax >= 90
        ))
    end
end

output_path = "results/ma_climate_summer2024.csv"
CSV.write(output_path, climate_data)

println("Created: $output_path")
println("Rows: $(nrow(climate_data))")
println("Sample:")
println(first(climate_data, 5))
