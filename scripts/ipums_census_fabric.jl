# ipums_census_fabric.jl
# Full 5-source fabric: Person + Visit + Climate + Location + Census
# Runs Q4 (heat-wave rate by income quartile) and Q5 (race x income).
# Run: julia --project=. scripts/ipums_census_fabric.jl

using AlgebraicRelations
using AlgebraicRelations.SQLACSets
using AlgebraicRelations.SQLACSets.Fabric
using Catlab
using DataFrames
using DuckDB
using Dates
using Statistics
using Printf
using CSV

const RACE_LABELS = Dict(
    8527 => "White", 8516 => "Black/African American",
    8515 => "Asian", 8657 => "American Indian/Alaska Native",
    8557 => "Native Hawaiian/Pacific Islander", 0 => "Unknown")
race_label(id::Int64) = get(RACE_LABELS, id, "Other($id)")

println("5-Source DataFabric: Person+Visit+Climate+Location+Census")

println("\n[1/5] Loading OMOP data (Person, Visit, Location)...")

omop_conn = DuckDB.DB("data/synthea_1M_3YR.duckdb")

person_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(p.person_id         AS INTEGER) AS person_id,
        CAST(p.gender_concept_id AS INTEGER) AS gender_concept_id,
        CAST(p.race_concept_id   AS INTEGER) AS race_concept_id,
        CAST(p.location_id       AS INTEGER) AS location_id
    FROM dbt_synthea_dev.person p
    WHERE p.person_id IN (
        SELECT DISTINCT person_id FROM dbt_synthea_dev.visit_occurrence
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

location_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(l.location_id AS INTEGER) AS location_id,
        COALESCE(l.city,   'Unknown')  AS city,
        COALESCE(l.state,  'MA')       AS state,
        COALESCE(l.zip,    '')         AS zip,
        COALESCE(l.county, '')         AS county_raw
    FROM dbt_synthea_dev.location l
    WHERE l.location_id IN (
        SELECT DISTINCT location_id FROM dbt_synthea_dev.person
        WHERE person_id IN (
            SELECT DISTINCT person_id FROM dbt_synthea_dev.visit_occurrence
            WHERE EXTRACT(YEAR  FROM visit_start_date) = 2024
            AND   EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
        )
        LIMIT 5000
    )
""") |> DataFrame

DuckDB.close(omop_conn)

for df in [person_df, visit_df, location_df]
    for col in names(df)
        eltype(df[!, col]) <: Int32 && (df[!, col] = Int64.(df[!, col]))
    end
end

# strip " County" so "Middlesex County" -> "Middlesex" (matches census)
location_df.loc_county = map(location_df.county_raw) do c
    isempty(c) ? "Unknown" : replace(c, " County" => "")
end

println("  $(nrow(person_df)) persons")
println("  $(nrow(visit_df)) visits")
println("  $(nrow(location_df)) unique locations")
println("  county distribution:")
for row in eachrow(sort(combine(groupby(location_df, :loc_county), nrow => :n), :n, rev=true))
    @printf("      %-20s %d\n", row.loc_county, row.n)
end

println("\n[2/5] Loading Climate CSV...")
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
println("  $(nrow(climate_df)) climate records (after dropping rows with missing temps)")

println("\n[3/5] Loading ACS Census data...")
census_df = CSV.read("results/ma_census_acs2022_REAL.csv", DataFrame,
    types=Dict(:county_fips => String))
# ACSets indexed columns need base String, not InlineStrings
for col in names(census_df)
    if nonmissingtype(eltype(census_df[!, col])) <: AbstractString
        census_df[!, col] = String.(census_df[!, col])
    end
end
println("  $(nrow(census_df)) MA counties")

println("DATA QUALITY REPORT")

println("\n[DQ-1] Climate (NOAA NCEI GHCND)")
@assert nrow(climate_df) == 459 "Expected 459 rows; got $(nrow(climate_df))"
println("  Rows: $(nrow(climate_df))  (5 stations x 92 days - 1 missing)")

dmin, dmax = minimum(climate_df.date), maximum(climate_df.date)
@assert dmin == Date(2024, 6, 1)
@assert dmax == Date(2024, 8, 31)
println("  Date range: $dmin to $dmax")

n_stations = length(unique(climate_df.station_id))
@assert n_stations == 5
println("  Stations: $n_stations")

for col in [:tmax, :tmin, :tavg, :heat_index, :precip]
    @assert count(ismissing, climate_df[!, col]) == 0
end
println("  Missing values: 0 in all numeric columns")

tmax_range = (round(minimum(climate_df.tmax),digits=1), round(maximum(climate_df.tmax),digits=1))
@assert tmax_range[1] > 50.0 && tmax_range[2] < 115.0
println("  tmax: $(tmax_range[1])F - $(tmax_range[2])F")

hw_days = length(unique(climate_df.date[climate_df.heat_wave]))
hw_rows = count(climate_df.heat_wave)
println("  Heat wave: $hw_days unique dates, $hw_rows station-days flagged")

println("\n[DQ-2] Census (ACS 2022)")
@assert nrow(census_df) == 14 "Expected 14 MA counties; got $(nrow(census_df))"
println("  Rows: $(nrow(census_df))")

expected_counties = Set(["Barnstable","Berkshire","Bristol","Dukes","Essex",
                          "Franklin","Hampden","Hampshire","Middlesex","Nantucket",
                          "Norfolk","Plymouth","Suffolk","Worcester"])
loaded_counties   = Set(census_df.county_name)
@assert isempty(setdiff(expected_counties, loaded_counties))
@assert isempty(setdiff(loaded_counties, expected_counties))
println("  All 14 expected counties present")

for col in [:county_name, :county_fips, :income_quartile]
    @assert count(ismissing, census_df[!, col]) == 0
end
for col in [:total_pop, :median_income]
    @assert count(x -> ismissing(x) || x <= 0, census_df[!, col]) == 0
end
println("  No missing values in key columns")

inc_min, inc_max = minimum(census_df.median_income), maximum(census_df.median_income)
@assert inc_min > 30_000 && inc_max < 250_000
println("  Median income range: \$$inc_min - \$$inc_max")

for q in ["Q1 (lowest)", "Q2", "Q3", "Q4 (highest)"]
    n = count(==(q), census_df.income_quartile)
    @assert n > 0
    println("  $(rpad(q,14)) - $n counties")
end

println("\n[DQ-3] Cross-Source Join Coverage (Location -> Census)")
loc_counties    = Set(filter(c -> c != "Unknown", location_df.loc_county))
census_counties = Set(census_df.county_name)
matched_counties   = intersect(loc_counties, census_counties)
unmatched_counties = setdiff(loc_counties, census_counties)

if !isempty(unmatched_counties)
    println("  WARNING: Location counties NOT in census: $(sort(collect(unmatched_counties)))")
else
    println("  All $(length(loc_counties)) OMOP location counties match a census row")
end

# visit traversal coverage (wrapped in let for Julia 1.12 soft-scope)
total_visits_in_df = nrow(visit_df)
matchable = let m = 0
    for row in eachrow(visit_df)
        pid = row.person_id
        p_row = findfirst(==(pid), person_df.person_id)
        p_row === nothing && continue
        loc_id_val = person_df.location_id[p_row]
        l_row = findfirst(==(loc_id_val), location_df.location_id)
        l_row === nothing && continue
        county = location_df.loc_county[l_row]
        county == "Unknown" && continue
        county in census_counties && (m += 1)
    end
    m
end
pct = round(100*matchable/total_visits_in_df, digits=1)
println("  Visits traversable Visit->Person->Location->Census: $matchable / $total_visits_in_df  ($pct%)")

println("\n  All checks passed")

println("\n[4/5] Defining schemas and creating ACSets...")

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

# use loc_id/loc_county (not location_id/county_name) to avoid catalog dedup
@present SchLocation(FreeSchema) begin
    Location::Ob
    LocId::AttrType; City::AttrType; State::AttrType
    Zip::AttrType; CountyRaw::AttrType; LocCounty::AttrType
    loc_id::Attr(Location, LocId)
    city::Attr(Location, City)
    state::Attr(Location, State)
    zip::Attr(Location, Zip)
    county_raw::Attr(Location, CountyRaw)
    loc_county::Attr(Location, LocCounty)
end
@acset_type LocationData(SchLocation, index=[:loc_id, :loc_county])

@present SchCensus(FreeSchema) begin
    Census::Ob
    CountyFips::AttrType; CountyName::AttrType; TotalPop::AttrType
    MedianIncome::AttrType; PctWhite::AttrType; PctBlack::AttrType
    PctAsian::AttrType; PctHispanic::AttrType; PctOwnerOcc::AttrType
    IncomeQuartile::AttrType
    county_fips::Attr(Census, CountyFips)
    county_name::Attr(Census, CountyName)
    total_pop::Attr(Census, TotalPop)
    median_income::Attr(Census, MedianIncome)
    pct_white::Attr(Census, PctWhite)
    pct_black::Attr(Census, PctBlack)
    pct_asian::Attr(Census, PctAsian)
    pct_hispanic::Attr(Census, PctHispanic)
    pct_owner_occ::Attr(Census, PctOwnerOcc)
    income_quartile::Attr(Census, IncomeQuartile)
end
@acset_type CensusData(SchCensus, index=[:county_fips, :county_name])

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

location_acset = LocationData{Int64, String, String, String, String, String}()
for row in eachrow(location_df)
    add_part!(location_acset, :Location,
        loc_id=row.location_id, city=row.city, state=row.state,
        zip=row.zip, county_raw=row.county_raw, loc_county=row.loc_county)
end

census_acset = CensusData{String, String, Int64, Int64,
                           Float64, Float64, Float64, Float64, Float64, String}()
for row in eachrow(census_df)
    add_part!(census_acset, :Census,
        county_fips=row.county_fips, county_name=row.county_name,
        total_pop=row.total_pop, median_income=row.median_income,
        pct_white=row.pct_white, pct_black=row.pct_black,
        pct_asian=row.pct_asian, pct_hispanic=row.pct_hispanic,
        pct_owner_occ=row.pct_owner_occ, income_quartile=row.income_quartile)
end

println("  Person  ACSet: $(nparts(person_acset,   :Person))   records")
println("  Visit   ACSet: $(nparts(visit_acset,    :Visit))    records")
println("  Climate ACSet: $(nparts(climate_acset,  :Climate))  records")
println("  Location ACSet: $(nparts(location_acset, :Location)) records")
println("  Census  ACSet: $(nparts(census_acset,   :Census))   records")

println("\n[5/5] Building 5-source DataFabric...")

fabric = DataFabric()

person_src_id   = add_source!(fabric, InMemory(person_acset),   :Person)
visit_src_id    = add_source!(fabric, InMemory(visit_acset),    :Visit)
climate_src_id  = add_source!(fabric, InMemory(climate_acset),  :Climate)
location_src_id = add_source!(fabric, InMemory(location_acset), :Location)
census_src_id   = add_source!(fabric, InMemory(census_acset),   :Census)

add_fk!(fabric, visit_src_id, climate_src_id,
    :Visit!visit_start_date => :Climate!date)

add_fk!(fabric, person_src_id, location_src_id,
    :Person!location_id => :Location!loc_id)

add_fk!(fabric, location_src_id, census_src_id,
    :Location!loc_county => :Census!county_name)

println("  FK 1: Visit.visit_start_date -> Climate.date")
println("  FK 2: Person.location_id     -> Location.loc_id")
println("  FK 3: Location.loc_county    -> Census.county_name")

println("\n--- 5-Source Fabric Structure ---")
display(fabric)

mkpath("results")
open("results/five_source_fabric_structure.txt", "w") do io
    redirect_stdout(io) do; println(fabric); end
end

println("QUERY 4: Heat-wave visit rate by income quartile")

all_c_rows = parts(climate_acset, :Climate)
hw_flags   = subpart(climate_acset, all_c_rows, :heat_wave)
hw_dates   = unique(subpart(climate_acset, all_c_rows[hw_flags], :date))
println("\n  Heat wave days: $(length(hw_dates))")

hw_visit_rows = vcat([incident(fabric, d, :visit_start_date) for d in hw_dates]...)
println("  Visits on heat wave days: $(length(hw_visit_rows))")

# traverse Visit -> Person -> Location -> Census for each visit
struct VisitGeo
    income_quartile::String
    county_name::String
    median_income::Int64
end

visit_geos, matched, unmatched_loc, unmatched_census = let vg=VisitGeo[], m=0, ul=0, uc=0
    for vr in hw_visit_rows
        pid    = subpart(visit_acset, vr, :person_id)
        p_rows = incident(person_acset, pid, :person_id)
        isempty(p_rows) && (ul += 1; continue)

        loc_id_val = subpart(person_acset, first(p_rows), :location_id)
        l_rows = incident(location_acset, loc_id_val, :loc_id)
        isempty(l_rows) && (ul += 1; continue)

        county = subpart(location_acset, first(l_rows), :loc_county)
        county == "Unknown" && (uc += 1; continue)
        c_rows = incident(census_acset, county, :county_name)
        isempty(c_rows) && (uc += 1; continue)

        cr = first(c_rows)
        push!(vg, VisitGeo(
            subpart(census_acset, cr, :income_quartile),
            county,
            subpart(census_acset, cr, :median_income)))
        m += 1
    end
    (vg, m, ul, uc)
end

println("  Matched across all 4 sources: $matched")
println("  Unmatched (location missing): $unmatched_loc")
println("  Unmatched (county->census):    $unmatched_census")

hw_df = DataFrame(
    income_quartile = [g.income_quartile for g in visit_geos],
    county_name     = [g.county_name     for g in visit_geos],
    median_income   = [g.median_income   for g in visit_geos])

q4_hw = combine(groupby(hw_df, :income_quartile), nrow => :hw_visits)

# total summer visits (denominator) - same traversal, all visit rows
all_visit_rows = parts(visit_acset, :Visit)
all_geos = String[]
for vr in all_visit_rows
    pid    = subpart(visit_acset, vr, :person_id)
    p_rows = incident(person_acset, pid, :person_id)
    isempty(p_rows) && continue
    loc_id_val = subpart(person_acset, first(p_rows), :location_id)
    l_rows = incident(location_acset, loc_id_val, :loc_id)
    isempty(l_rows) && continue
    county = subpart(location_acset, first(l_rows), :loc_county)
    county == "Unknown" && continue
    c_rows = incident(census_acset, county, :county_name)
    isempty(c_rows) && continue
    push!(all_geos, subpart(census_acset, first(c_rows), :income_quartile))
end

total_df = DataFrame(income_quartile = all_geos)
q4_total = combine(groupby(total_df, :income_quartile), nrow => :total_visits)

quartile_meta = combine(
    groupby(census_df, :income_quartile),
    :median_income => minimum => :inc_min,
    :median_income => maximum => :inc_max,
    :total_pop     => sum     => :quartile_pop)

q4 = leftjoin(q4_hw,    q4_total,      on=:income_quartile)
q4 = leftjoin(q4,       quartile_meta, on=:income_quartile)
q4.hw_rate_pct = 100.0 .* q4.hw_visits ./ q4.total_visits

sort!(q4, :income_quartile)

println("\n  Result - visits during heat waves as % of all summer visits:\n")
@printf("  %-16s  %-22s  %8s  %8s  %8s\n",
        "Quartile", "Median Income Range", "HW visits", "Total", "Rate (%)")
for row in eachrow(q4)
    @printf("  %-16s  \$%6d - \$%6d        %8d  %8d   %6.1f%%\n",
            row.income_quartile, row.inc_min, row.inc_max,
            row.hw_visits, row.total_visits, row.hw_rate_pct)
end

println("QUERY 5: Heat-wave visits by race x income quartile")

race_geo = [(income_quartile=g.income_quartile,
             race_label=race_label(subpart(person_acset,
                 first(incident(person_acset,
                     subpart(visit_acset, vr, :person_id), :person_id)),
                 :race_concept_id)))
            for (vr, g) in zip(hw_visit_rows, visit_geos)
            if !isempty(incident(person_acset,
                    subpart(visit_acset, vr, :person_id), :person_id))]

q5 = combine(
    groupby(DataFrame(race_geo), [:income_quartile, :race_label]),
    nrow => :hw_visits)
sort!(q5, [:income_quartile, :hw_visits], rev=[false, true])

println()
for q in ["Q1 (lowest)", "Q2", "Q3", "Q4 (highest)"]
    rows = filter(r -> r.income_quartile == q, eachrow(q5))
    isempty(rows) && continue
    println("  $q:")
    for r in rows
        @printf("    %-40s  %d visits\n", r.race_label, r.hw_visits)
    end
end

# save results
open("results/census_query_results.txt", "w") do io
    redirect_stdout(io) do
        println("QUERY 4 - Heat-wave visit rate by income quartile")
        println(q4)
        println()
        println("QUERY 5 - Heat-wave visits by race x income quartile")
        println(q5)
    end
end

println("\nDone!")
println("  results/five_source_fabric_structure.txt")
println("  results/census_query_results.txt")

println("""
\nFABRIC CHAIN:
  Visit --visit_start_date--> Climate  (FK1)
  Visit --person_id---------> Person
  Person--location_id-------> Location (FK2)
  Location--loc_county------> Census   (FK3)
""")
