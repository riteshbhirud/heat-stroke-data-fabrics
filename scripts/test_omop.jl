# test_omop.jl
# Quick exploration of the Synthea OMOP database to see what's in there.
# Run: julia --project=. scripts/test_omop.jl

using DuckDB
using DataFrames

println("OMOP CDM Synthea Database Exploration")

script_dir = @__DIR__
project_dir = dirname(script_dir)
db_path = joinpath(project_dir, "data", "synthea_1M_3YR.duckdb")

println("\nProject directory: $project_dir")
println("Database path: $db_path")
println("File exists: ", isfile(db_path))

if !isfile(db_path)
    error("Database file not found at: $db_path")
end

db = DuckDB.DB(db_path)

println("\nDATABASE STATISTICS")

person_count = DuckDB.query(db, "SELECT COUNT(*) as total FROM dbt_synthea_dev.person") |> DataFrame
println("  Total people:              $(person_count.total[1])")

visit_count = DuckDB.query(db, "SELECT COUNT(*) as total FROM dbt_synthea_dev.visit_occurrence") |> DataFrame
println("  Total visits:              $(visit_count.total[1])")

condition_count = DuckDB.query(db, "SELECT COUNT(*) as total FROM dbt_synthea_dev.condition_occurrence") |> DataFrame
println("  Total condition records:   $(condition_count.total[1])")

location_count = DuckDB.query(db, "SELECT COUNT(*) as total FROM dbt_synthea_dev.location") |> DataFrame
println("  Total locations:           $(location_count.total[1])")

println("\nSAMPLE PERSON DATA (first 5)")
people = DuckDB.query(db, """
    SELECT person_id, gender_concept_id, year_of_birth, race_concept_id, ethnicity_concept_id
    FROM dbt_synthea_dev.person
    LIMIT 5
""") |> DataFrame
println(people)

println("\nDEMOGRAPHICS BREAKDOWN")
demographics = DuckDB.query(db, """
    SELECT
        gender_concept_id,
        race_concept_id,
        ethnicity_concept_id,
        COUNT(*) as count
    FROM dbt_synthea_dev.person
    GROUP BY gender_concept_id, race_concept_id, ethnicity_concept_id
    ORDER BY count DESC
""") |> DataFrame
println(demographics)

println("\nConcept ID reference:")
println("  Gender: 8507=Male, 8532=Female")
println("  Race: 8527=White, 8515=Asian, 8516=Black, 0=Unknown")
println("  Ethnicity: 38003563=Hispanic, 38003564=Not Hispanic")

println("\nSAMPLE LOCATIONS (first 10)")
locations = DuckDB.query(db, """
    SELECT location_id, city, state, zip, latitude, longitude
    FROM dbt_synthea_dev.location
    LIMIT 10
""") |> DataFrame
println(locations)

println("\nSTATES IN DATASET")
states = DuckDB.query(db, """
    SELECT state, COUNT(DISTINCT location_id) as location_count
    FROM dbt_synthea_dev.location
    GROUP BY state
    ORDER BY location_count DESC
    LIMIT 10
""") |> DataFrame
println(states)

println("\nHEAT-RELATED CONDITIONS CHECK")
heat = DuckDB.query(db, """
    SELECT condition_source_value, COUNT(*) as count
    FROM dbt_synthea_dev.condition_occurrence
    WHERE condition_source_value LIKE 'T67%'
    GROUP BY condition_source_value
""") |> DataFrame

if nrow(heat) > 0
    println("Found heat stroke conditions (ICD-10 T67.x):")
    println(heat)
else
    println("No T67.x (heat stroke) codes found in synthetic data")
    println("Using ED visits during summer months as proxy instead")
end

println("\nTOP 10 MOST COMMON CONDITIONS")
top_conditions = DuckDB.query(db, """
    SELECT
        condition_source_value,
        COUNT(*) as occurrence_count
    FROM dbt_synthea_dev.condition_occurrence
    GROUP BY condition_source_value
    ORDER BY occurrence_count DESC
    LIMIT 10
""") |> DataFrame
println(top_conditions)

println("\nTEMPORAL COVERAGE")
date_range = DuckDB.query(db, """
    SELECT
        MIN(condition_start_date) as earliest_condition,
        MAX(condition_start_date) as latest_condition
    FROM dbt_synthea_dev.condition_occurrence
""") |> DataFrame
println(date_range)
println("Dataset spans: $(date_range.earliest_condition[1]) to $(date_range.latest_condition[1])")

DuckDB.close(db)

println("DATABASE TEST COMPLETED")
