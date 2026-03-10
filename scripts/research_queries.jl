# research_queries.jl
# Three research queries over the 3-source fabric (Person + Visit + Climate).
# Run: julia --project=. scripts/research_queries.jl

using AlgebraicRelations
using AlgebraicRelations.SQLACSets
using AlgebraicRelations.SQLACSets.Fabric
using Catlab
using DataFrames
using DuckDB
using Dates
using Statistics
using Printf

const RACE_LABELS = Dict(
    8527 => "White",
    8516 => "Black / African American",
    8515 => "Asian",
    8657 => "American Indian / Alaska Native",
    8557 => "Native Hawaiian / Pacific Islander",
       0 => "Unknown / Not Recorded"
)
race_label(id::Int64) = get(RACE_LABELS, id, "Other (concept_id=$id)")

println("Setting up DataFabric...")

omop_conn = DuckDB.DB("data/synthea_1M_3YR.duckdb")

person_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(p.person_id        AS INTEGER) AS person_id,
        CAST(p.gender_concept_id AS INTEGER) AS gender_concept_id,
        CAST(p.race_concept_id  AS INTEGER) AS race_concept_id,
        CAST(p.location_id      AS INTEGER) AS location_id
    FROM dbt_synthea_dev.person p
    WHERE p.person_id IN (
        SELECT DISTINCT person_id
        FROM dbt_synthea_dev.visit_occurrence
        WHERE EXTRACT(YEAR  FROM visit_start_date) = 2024
        AND   EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
    )
    LIMIT 5000
""") |> DataFrame

visit_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(visit_occurrence_id AS INTEGER) AS visit_occurrence_id,
        CAST(person_id           AS INTEGER) AS person_id,
        DATE(visit_start_date)               AS visit_start_date
    FROM dbt_synthea_dev.visit_occurrence
    WHERE EXTRACT(YEAR  FROM visit_start_date) = 2024
    AND   EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
    LIMIT 5000
""") |> DataFrame

DuckDB.close(omop_conn)

for df in [person_df, visit_df]
    for col in names(df)
        eltype(df[!, col]) <: Int32 && (df[!, col] = Int64.(df[!, col]))
    end
end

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

# schemas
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

# populate ACSets
person_acset = PersonData{Int64, Int64, Int64, Int64}()
for row in eachrow(person_df)
    add_part!(person_acset, :Person,
        person_id=row.person_id, gender_concept_id=row.gender_concept_id,
        race_concept_id=row.race_concept_id, location_id=row.location_id)
end

visit_acset = VisitData{Int64, Int64, Date}()
for row in eachrow(visit_df)
    add_part!(visit_acset, :Visit,
        visit_occurrence_id=row.visit_occurrence_id,
        person_id=row.person_id, visit_start_date=row.visit_start_date)
end

climate_acset = ClimateData{Date, String, String,
                             Float64, Float64, Float64, Float64,
                             Float64, Float64, Float64, Bool}()
for row in eachrow(climate_df)
    add_part!(climate_acset, :Climate,
        date=row.date, station_id=row.station_id, station_name=row.station_name,
        latitude=row.latitude, longitude=row.longitude,
        tmax=row.tmax, tmin=row.tmin, tavg=row.tavg,
        heat_index=row.heat_index, precip=row.precip, heat_wave=row.heat_wave)
end

# build fabric
fabric = DataFabric()
person_src_id  = add_source!(fabric, InMemory(person_acset),  :Person)
visit_src_id   = add_source!(fabric, InMemory(visit_acset),   :Visit)
climate_src_id = add_source!(fabric, InMemory(climate_acset), :Climate)
add_fk!(fabric, visit_src_id, climate_src_id,
    :Visit!visit_start_date => :Climate!date)

println("Fabric ready: $(nparts(person_acset, :Person)) persons | " *
        "$(nparts(visit_acset, :Visit)) visits | " *
        "$(nparts(climate_acset, :Climate)) climate records\n")

# helpers
function lookup_race(pid::Int64)::Int64
    rows = incident(fabric, pid, :person_id)
    isempty(rows) ? Int64(0) : subpart(person_acset, first(rows), :race_concept_id)
end

visits_for_date(d::Date) = incident(fabric, d, :visit_start_date)

println("QUERY 1: Visits on high heat-index days (avg heat_index > 90F)")

all_climate_rows = parts(climate_acset, :Climate)
all_dates_c = subpart(climate_acset, all_climate_rows, :date)
all_hi      = subpart(climate_acset, all_climate_rows, :heat_index)

climate_by_date = combine(
    groupby(DataFrame(date=all_dates_c, heat_index=all_hi), :date),
    :heat_index => mean => :avg_heat_index)

hot_days  = filter(r -> r.avg_heat_index > 90.0, eachrow(climate_by_date))
hot_dates = Date[r.date for r in hot_days]

println("  $(length(hot_dates)) days where avg heat_index > 90F\n")

visit_rows_q1 = vcat([visits_for_date(d) for d in hot_dates]...)

q1 = DataFrame(
    visit_occurrence_id = subpart(visit_acset, visit_rows_q1, :visit_occurrence_id),
    person_id           = subpart(visit_acset, visit_rows_q1, :person_id),
    date                = subpart(visit_acset, visit_rows_q1, :visit_start_date))

q1 = leftjoin(q1, select(climate_by_date, :date, :avg_heat_index), on = :date)
sort!(q1, [:date, :avg_heat_index], rev=[false, true])

println("  Result: $(nrow(q1)) visits on high heat-index days")
println("  Sample (first 10 rows):")
println(first(q1, 10))
println()

println("QUERY 2: Visit count by race on heat wave days")

all_hw_flags = subpart(climate_acset, all_climate_rows, :heat_wave)
hw_climate_rows = all_climate_rows[all_hw_flags]
hw_dates = unique(subpart(climate_acset, hw_climate_rows, :date))

println("  $(length(hw_dates)) heat wave days in climate record")

hw_visit_rows = vcat([visits_for_date(d) for d in hw_dates]...)
println("  $(length(hw_visit_rows)) total visits on heat wave days")

hw_pids  = subpart(visit_acset, hw_visit_rows, :person_id)
hw_races = [lookup_race(pid) for pid in hw_pids]

q2 = combine(
    groupby(DataFrame(race_concept_id=hw_races), :race_concept_id),
    nrow => :visit_count)
q2.race_label = race_label.(q2.race_concept_id)
sort!(q2, :visit_count, rev=true)

println("\n  Result:")
for row in eachrow(q2)
    @printf("    %-40s  %d visits\n", row.race_label, row.visit_count)
end
println()

println("QUERY 3: ED visit rate during heat waves by race")

hw_by_race = select(q2, :race_concept_id, :visit_count => :hw_visits)

all_visit_rows = parts(visit_acset, :Visit)
all_pids  = subpart(visit_acset, all_visit_rows, :person_id)
all_races = [lookup_race(pid) for pid in all_pids]

total_by_race = combine(
    groupby(DataFrame(race_concept_id=all_races), :race_concept_id),
    nrow => :total_visits)

q3 = leftjoin(hw_by_race, total_by_race, on=:race_concept_id)
q3.race_label         = race_label.(q3.race_concept_id)
q3.hw_rate_pct        = 100.0 .* q3.hw_visits ./ q3.total_visits
sort!(q3, :hw_rate_pct, rev=true)

println("\n  Result (visits during heat waves as % of all summer visits):\n")
@printf("  %-40s  %8s  %8s  %8s\n",
        "Race", "HW visits", "Total", "Rate (%)")
for row in eachrow(q3)
    @printf("  %-40s  %8d  %8d  %8.1f%%\n",
            row.race_label, row.hw_visits, row.total_visits, row.hw_rate_pct)
end

println()
println("FABRIC CONTRIBUTION SUMMARY")
println("""
  The DataFabric unified three heterogeneous sources:
    1. Person  (DuckDB)
    2. Visit   (DuckDB)
    3. Climate (NOAA GHCND CSV)

  FK registered: Visit.visit_start_date -> Climate.date
  Query pattern: incident() for indexed lookups, subpart() for reads
""")

# save results
mkpath("results")
open("results/query_results.txt", "w") do io
    redirect_stdout(io) do
        println("QUERY 1 - Visits on high heat-index days (avg > 90F)")
        println("Rows: $(nrow(q1))")
        println(q1)
        println()
        println("QUERY 2 - Visit count by race on heat wave days")
        println(q2)
        println()
        println("QUERY 3 - Heat wave visit rate by race")
        println(q3)
    end
end

println("Results saved to results/query_results.txt")
