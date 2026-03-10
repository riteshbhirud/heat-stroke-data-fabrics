# Extends Person+Visit fabric with Climate as 3rd source, registers temporal FK.
using AlgebraicRelations
using AlgebraicRelations.SQLACSets
using AlgebraicRelations.SQLACSets.Fabric
using Catlab
using DataFrames
using DuckDB
using Dates
using Statistics
using Printf

println("PART 1: Loading OMOP data")

omop_conn = DuckDB.DB("data/synthea_1M_3YR.duckdb")

person_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(person_id AS INTEGER) as person_id,
        CAST(gender_concept_id AS INTEGER) as gender_concept_id,
        CAST(race_concept_id AS INTEGER) as race_concept_id,
        CAST(location_id AS INTEGER) as location_id
    FROM dbt_synthea_dev.person
    LIMIT 1000
""") |> DataFrame

visit_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(visit_occurrence_id AS INTEGER) as visit_occurrence_id,
        CAST(person_id AS INTEGER) as person_id,
        DATE(visit_start_date) as visit_start_date
    FROM dbt_synthea_dev.visit_occurrence
    WHERE EXTRACT(YEAR FROM visit_start_date) = 2024
    AND EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
    LIMIT 5000
""") |> DataFrame

DuckDB.close(omop_conn)

for df in [person_df, visit_df]
    for col in names(df)
        if eltype(df[!, col]) <: Int32
            df[!, col] = Int64.(df[!, col])
        end
    end
end

println("  $(nrow(person_df)) people loaded")
println("  $(nrow(visit_df)) summer 2024 visits loaded")

println("PART 2: Loading climate CSV")

csv_conn = DuckDB.DB()
climate_df = DuckDB.query(csv_conn, """
    SELECT
        CAST(date       AS DATE)    AS date,
        station_id, station_name,
        CAST(latitude   AS DOUBLE)  AS latitude,
        CAST(longitude  AS DOUBLE)  AS longitude,
        CAST(tmax       AS DOUBLE)  AS tmax,
        CAST(tmin       AS DOUBLE)  AS tmin,
        CAST(tavg       AS DOUBLE)  AS tavg,
        CAST(heat_index AS DOUBLE)  AS heat_index,
        CAST(precip     AS DOUBLE)  AS precip,
        CAST(heat_wave  AS BOOLEAN) AS heat_wave
    FROM read_csv_auto('results/ma_climate_summer2024_REAL.csv', header=true)
""") |> DataFrame
DuckDB.close(csv_conn)
climate_df = dropmissing(climate_df, [:tmax, :tmin, :tavg, :heat_index])

println("  $(nrow(climate_df)) climate records loaded")
println("  date range: $(minimum(climate_df.date)) to $(maximum(climate_df.date))")
println("  stations:   $(length(unique(climate_df.station_id)))")

println("DATA QUALITY CHECKS - Climate")

@assert nrow(climate_df) == 459 "Expected 459 rows; got $(nrow(climate_df))"
println("  Row count: $(nrow(climate_df))  (5 stations x 92 days - 1 missing)")

dmin, dmax = minimum(climate_df.date), maximum(climate_df.date)
@assert dmin == Date(2024, 6, 1)
@assert dmax == Date(2024, 8, 31)
println("  Date range: $dmin to $dmax")

n_stations = length(unique(climate_df.station_id))
@assert n_stations == 5
println("  Stations: $n_stations")
for sid in sort(unique(climate_df.station_id))
    n = count(==(sid), climate_df.station_id)
    sname = first(climate_df.station_name[climate_df.station_id .== sid])
    println("    $sid  ($n days)  $sname")
end

for col in [:date, :station_id, :tmax, :tmin, :tavg, :heat_index, :precip, :heat_wave]
    @assert count(ismissing, climate_df[!, col]) == 0
end
println("  Missing values: 0 in all key columns")

tmax_min, tmax_max = minimum(climate_df.tmax), maximum(climate_df.tmax)
@assert tmax_min > 50.0 && tmax_max < 115.0
@assert all(climate_df.tmax .> climate_df.tmin)
println("  tmax: $(round(tmax_min,digits=1))F - $(round(tmax_max,digits=1))F")

n_hw = count(climate_df.heat_wave)
hw_unique_dates = length(unique(climate_df.date[climate_df.heat_wave]))
println("  Heat wave rows: $n_hw station-days, $hw_unique_dates unique dates")

prcp_max = maximum(climate_df.precip)
@assert prcp_max < 10.0
println("  Precip range: 0.0 - $(round(prcp_max,digits=2)) inches")

visit_dates_set   = Set(visit_df.visit_start_date)
climate_dates_set = Set(unique(climate_df.date))
n_overlap = length(intersect(visit_dates_set, climate_dates_set))
println("  Visit/climate date overlap: $n_overlap of $(length(visit_dates_set)) visit days")

println("\n  All climate checks passed")

println("PART 3: Defining schemas")

@present SchPerson(FreeSchema) begin
    Person::Ob
    PersonId::AttrType; Gender::AttrType; Race::AttrType; LocationId::AttrType
    person_id::Attr(Person, PersonId)
    gender_concept_id::Attr(Person, Gender)
    race_concept_id::Attr(Person, Race)
    location_id::Attr(Person, LocationId)
end
@acset_type PersonData(SchPerson, index=[:person_id])

@present SchVisit(FreeSchema) begin
    Visit::Ob
    VisitId::AttrType; PersonId::AttrType; VisitDate::AttrType
    visit_occurrence_id::Attr(Visit, VisitId)
    person_id::Attr(Visit, PersonId)
    visit_start_date::Attr(Visit, VisitDate)
end
@acset_type VisitData(SchVisit, index=[:person_id, :visit_start_date])

@present SchClimate(FreeSchema) begin
    Climate::Ob
    ClimateDate::AttrType; StationId::AttrType; StationName::AttrType
    Lat::AttrType; Lon::AttrType; TMax::AttrType; TMin::AttrType
    TAvg::AttrType; HeatIndex::AttrType; Precip::AttrType; HeatWave::AttrType
    date::Attr(Climate, ClimateDate)
    station_id::Attr(Climate, StationId); station_name::Attr(Climate, StationName)
    latitude::Attr(Climate, Lat);         longitude::Attr(Climate, Lon)
    tmax::Attr(Climate, TMax);            tmin::Attr(Climate, TMin)
    tavg::Attr(Climate, TAvg);            heat_index::Attr(Climate, HeatIndex)
    precip::Attr(Climate, Precip);        heat_wave::Attr(Climate, HeatWave)
end
@acset_type ClimateData(SchClimate, index=[:date, :station_id])

println("  SchPerson, SchVisit, SchClimate defined")

println("PART 4: Creating ACSets")

person_acset = PersonData{Int64, Int64, Int64, Int64}()
for row in eachrow(person_df)
    add_part!(person_acset, :Person,
        person_id=row.person_id, gender_concept_id=row.gender_concept_id,
        race_concept_id=row.race_concept_id, location_id=row.location_id)
end
println("  Person ACSet: $(nparts(person_acset, :Person)) records")

visit_acset = VisitData{Int64, Int64, Date}()
for row in eachrow(visit_df)
    add_part!(visit_acset, :Visit,
        visit_occurrence_id=row.visit_occurrence_id,
        person_id=row.person_id, visit_start_date=row.visit_start_date)
end
println("  Visit ACSet: $(nparts(visit_acset, :Visit)) records")

climate_acset = ClimateData{Date, String, String, Float64, Float64, Float64, Float64, Float64, Float64, Float64, Bool}()
for row in eachrow(climate_df)
    add_part!(climate_acset, :Climate,
        date=row.date, station_id=row.station_id, station_name=row.station_name,
        latitude=row.latitude, longitude=row.longitude,
        tmax=row.tmax, tmin=row.tmin, tavg=row.tavg,
        heat_index=row.heat_index, precip=row.precip, heat_wave=row.heat_wave)
end
println("  Climate ACSet: $(nparts(climate_acset, :Climate)) records")


println("PART 5: Building DataFabric")

fabric = DataFabric()
person_src_id  = add_source!(fabric, InMemory(person_acset),  :Person)
visit_src_id   = add_source!(fabric, InMemory(visit_acset),   :Visit)
climate_src_id = add_source!(fabric, InMemory(climate_acset), :Climate)

println("  Person  source added  (node id = $person_src_id)")
println("  Visit   source added  (node id = $visit_src_id)")
println("  Climate source added  (node id = $climate_src_id)")


println("PART 6: Registering temporal relationship")

fk_edge_id = add_fk!(fabric, visit_src_id, climate_src_id,
    :Visit!visit_start_date => :Climate!date)

println("  FK edge registered (edge id = $fk_edge_id)")
println("  Visit.visit_start_date -> Climate.date")


println("PART 7: Verification")

println("\n--- Fabric structure ---")
display(fabric)

println("\n--- Source counts ---")
println("  Person:  $(nparts(person_acset,  :Person))  records")
println("  Visit:   $(nparts(visit_acset,   :Visit))   records")
println("  Climate: $(nparts(climate_acset, :Climate)) records")

println("\n--- Date overlap ---")
visit_dates   = Set(visit_df.visit_start_date)
climate_dates = Set(climate_df.date)
overlap       = intersect(visit_dates, climate_dates)
println("  Visit dates:   $(length(visit_dates)) unique days")
println("  Climate dates: $(length(climate_dates)) unique days ($(length(unique(climate_df.station_id))) stations)")
println("  Overlap:       $(length(overlap)) matching days")

println("\n--- Sample temporal join ---")
sample_days = sort(collect(overlap))[1:min(5, length(overlap))]
for day in sample_days
    v_rows = incident(visit_acset, day, :visit_start_date)
    c_rows = incident(climate_acset, day, :date)
    n_heatwave = count(r -> subpart(climate_acset, r, :heat_wave), c_rows)
    avg_tmax   = isempty(c_rows) ? NaN :
                 mean(subpart(climate_acset, r, :tmax) for r in c_rows)
    @printf("  %s  ->  %d visits  |  %d stations  |  avg tmax %.1fF  |  heat_wave: %s\n",
            day, length(v_rows), length(c_rows), avg_tmax,
            n_heatwave > 0 ? "YES" : "no")
end

println("\n--- Catalog FK registrations ---")
cat = fabric.catalog
for fk in parts(cat, :FK)
    from_col  = subpart(cat, fk, :from)
    to_col    = subpart(cat, fk, :to)
    from_name = subpart(cat, from_col, :cname)
    to_name   = subpart(cat, to_col,   :cname)
    from_tab  = subpart(cat, subpart(cat, from_col, :table), :tname)
    to_tab    = subpart(cat, subpart(cat, to_col,   :table), :tname)
    println("  FK[$fk]: $from_tab.$from_name -> $to_tab.$to_name")
end

mkpath("results")
open("results/three_source_fabric_structure.txt", "w") do io
    redirect_stdout(io) do
        println(fabric)
    end
end

summary = """
THREE-SOURCE FABRIC SUMMARY

Sources: 3 (all InMemory)
  1. Person  - $(nparts(person_acset,  :Person))  records
  2. Visit   - $(nparts(visit_acset,   :Visit))   records
  3. Climate - $(nparts(climate_acset, :Climate)) records

Relationships:
  Visit.visit_start_date -> Climate.date  (temporal FK, edge id=$fk_edge_id)

Date overlap: $(length(overlap)) days where visits and climate data both exist
"""
open("results/three_source_fabric_summary.txt", "w") do io
    write(io, summary)
end

println("\nDone!")
println("  results/three_source_fabric_structure.txt")
println("  results/three_source_fabric_summary.txt")
