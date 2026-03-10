# Basic 2-source fabric (Person + Visit) to test the setup works.

using AlgebraicRelations
using AlgebraicRelations.SQLACSets
using AlgebraicRelations.SQLACSets.Fabric
using Catlab
using DataFrames
using DuckDB
using Dates

println("Creating example fabric with OMOP data...")

omop_path = "data/synthea_1M_3YR.duckdb"
omop_conn = DuckDB.DB(omop_path)

person_df = DuckDB.query(omop_conn, """
    SELECT
        CAST(person_id AS INTEGER) as person_id,
        CAST(gender_concept_id AS INTEGER) as gender_concept_id,
        CAST(race_concept_id AS INTEGER) as race_concept_id,
        CAST(location_id AS INTEGER) as location_id
    FROM dbt_synthea_dev.person
    LIMIT 1000
""") |> DataFrame

println("Loaded $(nrow(person_df)) people")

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

println("Loaded $(nrow(visit_df)) visits")

DuckDB.close(omop_conn)

# int32 -> int64 for ACSets
for col in names(person_df)
    if eltype(person_df[!, col]) <: Int32
        person_df[!, col] = Int64.(person_df[!, col])
    end
end
for col in names(visit_df)
    if eltype(visit_df[!, col]) <: Int32
        visit_df[!, col] = Int64.(visit_df[!, col])
    end
end

# define schemas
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

println("\nCreating ACSets from DataFrames...")

person_acset = PersonData{Int64, Int64, Int64, Int64}()
for row in eachrow(person_df)
    add_part!(person_acset, :Person,
        person_id=row.person_id, gender_concept_id=row.gender_concept_id,
        race_concept_id=row.race_concept_id, location_id=row.location_id)
end
println("Created Person ACSet ($(nparts(person_acset, :Person)) people)")

visit_acset = VisitData{Int64, Int64, Date}()
for row in eachrow(visit_df)
    add_part!(visit_acset, :Visit,
        visit_occurrence_id=row.visit_occurrence_id,
        person_id=row.person_id, visit_start_date=row.visit_start_date)
end
println("Created Visit ACSet ($(nparts(visit_acset, :Visit)) visits)")

# build fabric
fabric = DataFabric()

println("\nBuilding fabric...")

person_src = InMemory(person_acset)
add_source!(fabric, person_src, :Person)
println("Added Person (InMemory)")

visit_src = InMemory(visit_acset)
add_source!(fabric, visit_src, :Visit)
println("Added Visit (InMemory)")

println("Current Fabric State:")
display(fabric)

mkpath("results")
open("results/current_fabric_structure.txt", "w") do io
    redirect_stdout(io) do
        println(fabric)
    end
end

summary = """
CURRENT FABRIC SUMMARY

Sources: 2 (both InMemory)
- Person: person_id, gender_concept_id, race_concept_id, location_id
- Visit: visit_occurrence_id, person_id, visit_start_date

Records:
- People: $(nparts(person_acset, :Person))
- Visits: $(nparts(visit_acset, :Visit))

Sample Person data:
$(first(person_df, 3))

Sample Visit data:
$(first(visit_df, 3))
"""

open("results/fabric_summary.txt", "w") do io
    write(io, summary)
end

println("\nDone!")
println("  results/current_fabric_structure.txt")
println("  results/fabric_summary.txt")
