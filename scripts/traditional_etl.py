# traditional_etl.py
# Traditional pandas/SQL approach to the same analysis as the data fabric scripts.
# Run: pip install duckdb pandas numpy && python scripts/traditional_etl.py
# Output: results/traditional_query_results.txt

import duckdb
import pandas as pd
import numpy as np
from pathlib import Path

RACE_LABELS = {
    8527: "White",
    8516: "Black/African American",
    8515: "Asian",
    8657: "American Indian/Alaska Native",
    8557: "Native Hawaiian/Pacific Islander",
    0:    "Unknown",
}

print("Loading OMOP data from DuckDB...")

omop = duckdb.connect("data/synthea_1M_3YR.duckdb", read_only=True)

# load persons first with ORDER BY so we get a deterministic cohort
# (without ORDER BY, two independent LIMIT queries can return disjoint sets)
persons_raw = omop.execute("""
    SELECT
        CAST(p.person_id         AS INTEGER) AS person_id,
        CAST(p.gender_concept_id AS INTEGER) AS gender_concept_id,
        CAST(p.race_concept_id   AS INTEGER) AS race_concept_id,
        CAST(p.location_id       AS INTEGER) AS location_id
    FROM dbt_synthea_dev.person p
    WHERE p.person_id IN (
        SELECT DISTINCT person_id
        FROM dbt_synthea_dev.visit_occurrence
        WHERE EXTRACT(YEAR  FROM visit_start_date) = 2024
        AND   EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
    )
    ORDER BY p.person_id
    LIMIT 5000
""").df()

# register as view so visits query can filter to same persons
omop.register("cohort_persons", persons_raw)

visits_raw = omop.execute("""
    SELECT
        CAST(visit_occurrence_id AS INTEGER) AS visit_occurrence_id,
        CAST(person_id           AS INTEGER) AS person_id,
        CAST(visit_start_date    AS DATE)    AS visit_date
    FROM dbt_synthea_dev.visit_occurrence
    WHERE EXTRACT(YEAR  FROM visit_start_date) = 2024
    AND   EXTRACT(MONTH FROM visit_start_date) BETWEEN 6 AND 8
    AND   person_id IN (SELECT person_id FROM cohort_persons)
""").df()

locations_raw = omop.execute("""
    SELECT
        CAST(l.location_id AS INTEGER)   AS location_id,
        COALESCE(l.city,   'Unknown')    AS city,
        COALESCE(l.state,  'MA')         AS state,
        COALESCE(l.zip,    '')           AS zip,
        COALESCE(l.county, '')           AS county_raw
    FROM dbt_synthea_dev.location l
    WHERE l.location_id IN (SELECT DISTINCT location_id FROM cohort_persons)
""").df()

omop.close()

# int32 -> int64
for df in [persons_raw, visits_raw, locations_raw]:
    for col in df.columns:
        if df[col].dtype == "int32":
            df[col] = df[col].astype("int64")

visits_raw["visit_date"] = pd.to_datetime(visits_raw["visit_date"]).dt.date

print(f"  {len(persons_raw):,} persons")
print(f"  {len(visits_raw):,} visits")
print(f"  {len(locations_raw):,} locations")

print("\nLoading climate CSV...")
climate_raw = pd.read_csv("results/ma_climate_summer2024_REAL.csv")
climate_raw["date"] = pd.to_datetime(climate_raw["date"]).dt.date
climate_raw["heat_wave"] = climate_raw["heat_wave"].map(
    {"true": True, "false": False, True: True, False: False}
).astype(bool)
float_cols = ["tmax", "tmin", "tavg", "heat_index", "precip", "latitude", "longitude"]
for col in float_cols:
    climate_raw[col] = pd.to_numeric(climate_raw[col], errors="coerce")
print(f"  {len(climate_raw):,} climate records across {climate_raw['station_id'].nunique()} stations")

print("\nLoading census CSV...")
census_raw = pd.read_csv("results/ma_census_acs2022_REAL.csv", dtype={"county_fips": str})
print(f"  {len(census_raw):,} counties")

# strip " County" from OMOP location county names
locations_raw["county"] = (
    locations_raw["county_raw"]
    .str.replace(r"\s+County$", "", regex=True)
    .str.strip()
    .replace("", "Unknown")
)

persons_raw["race_label"] = persons_raw["race_concept_id"].map(RACE_LABELS).fillna(
    persons_raw["race_concept_id"].astype(str).apply(lambda x: f"Other (concept_id={x})")
)

print("\nBuilding joined master table...")

visit_person = visits_raw.merge(persons_raw, on="person_id", how="left")

visit_person_loc = visit_person.merge(
    locations_raw[["location_id", "city", "state", "county"]],
    on="location_id",
    how="left",
)

visit_full = visit_person_loc.merge(
    census_raw.rename(columns={"county_name": "county"}),
    on="county",
    how="left",
)

# aggregate climate to daily level then join
climate_daily = (
    climate_raw.groupby("date")
    .agg(
        avg_heat_index=("heat_index", "mean"),
        avg_tmax=("tmax", "mean"),
        heat_wave=("heat_wave", "any"),
    )
    .reset_index()
)

master = visit_full.merge(
    climate_daily.rename(columns={"date": "visit_date"}),
    on="visit_date",
    how="left",
)

print(f"  Master table: {len(master):,} rows x {len(master.columns)} columns")

print("QUERY 1: Visits on high heat-index days (avg > 90F)")

q1 = master[master["avg_heat_index"] > 90.0][
    ["visit_occurrence_id", "person_id", "visit_date", "avg_heat_index"]
].sort_values(["visit_date", "avg_heat_index"], ascending=[True, False])

print(f"\n  {len(q1):,} visits on high heat-index days")
print("\n  Sample (first 10 rows):")
print(q1.head(10).to_string(index=False))

print("QUERY 2: Visit count by race on heat-wave days")

hw_visits = master[master["heat_wave"] == True]  # noqa: E712
hw_by_race = (
    hw_visits.groupby("race_label", dropna=False)
    .size()
    .reset_index(name="visit_count")
    .sort_values("visit_count", ascending=False)
)

print(f"\n  {master['heat_wave'].sum():,} total visits on heat-wave days")
print(f"\n  {'Race':<42} {'Visits':>8}")
for _, row in hw_by_race.iterrows():
    print(f"  {str(row['race_label']):<42} {int(row['visit_count']):>8,}")

print("QUERY 3: Heat-wave visit rate by race")

total_by_race = (
    master.groupby("race_label", dropna=False)
    .size()
    .reset_index(name="total_visits")
)

q3 = hw_by_race.merge(total_by_race, on="race_label", how="left")
q3["hw_rate_pct"] = 100.0 * q3["visit_count"] / q3["total_visits"]
q3 = q3.sort_values("hw_rate_pct", ascending=False)

print(f"\n  {'Race':<42} {'HW visits':>9} {'Total':>8} {'Rate (%)':>9}")
for _, row in q3.iterrows():
    print(
        f"  {str(row['race_label']):<42} "
        f"{int(row['visit_count']):>9,} "
        f"{int(row['total_visits']):>8,} "
        f"{row['hw_rate_pct']:>8.1f}%"
    )

print("QUERY 4: Heat-wave visit rate by income quartile")

master_matched = master.dropna(subset=["income_quartile"])

hw_by_quartile = (
    master_matched[master_matched["heat_wave"] == True]  # noqa
    .groupby("income_quartile").size()
    .reset_index(name="hw_visits")
)

total_by_quartile = (
    master_matched.groupby("income_quartile").size()
    .reset_index(name="total_visits")
)

quartile_meta = (
    census_raw.groupby("income_quartile")
    .agg(inc_min=("median_income", "min"), inc_max=("median_income", "max"))
    .reset_index()
)

q4 = hw_by_quartile.merge(total_by_quartile, on="income_quartile")
q4 = q4.merge(quartile_meta, on="income_quartile")
q4["hw_rate_pct"] = 100.0 * q4["hw_visits"] / q4["total_visits"]
q4 = q4.sort_values("income_quartile")

print(f"\n  {'Quartile':<16}  {'Median Income Range':<22}  "
      f"{'HW visits':>9} {'Total':>8} {'Rate (%)':>9}")
for _, row in q4.iterrows():
    print(
        f"  {row['income_quartile']:<16}  "
        f"${row['inc_min']:>6,} - ${row['inc_max']:>6,}        "
        f"{int(row['hw_visits']):>9,} "
        f"{int(row['total_visits']):>8,} "
        f"{row['hw_rate_pct']:>8.1f}%"
    )

print("QUERY 5: Heat-wave visits by race x income quartile")

q5 = (
    master_matched[master_matched["heat_wave"] == True]  # noqa
    .groupby(["income_quartile", "race_label"]).size()
    .reset_index(name="hw_visits")
    .sort_values(["income_quartile", "hw_visits"], ascending=[True, False])
)

print()
for quartile in ["Q1 (lowest)", "Q2", "Q3", "Q4 (highest)"]:
    subset = q5[q5["income_quartile"] == quartile]
    if subset.empty:
        continue
    print(f"  {quartile}:")
    for _, row in subset.iterrows():
        print(f"    {str(row['race_label']):<42}  {int(row['hw_visits'])} visits")

Path("results").mkdir(exist_ok=True)
with open("results/traditional_query_results.txt", "w") as f:
    f.write("QUERY 1 - Visits on high heat-index days\n")
    f.write(q1.to_string(index=False) + "\n\n")
    f.write("QUERY 2 - Visit count by race on heat-wave days\n")
    f.write(hw_by_race.to_string(index=False) + "\n\n")
    f.write("QUERY 3 - Heat-wave visit rate by race\n")
    f.write(q3.to_string(index=False) + "\n\n")
    f.write("QUERY 4 - Heat-wave visit rate by income quartile\n")
    f.write(q4.to_string(index=False) + "\n\n")
    f.write("QUERY 5 - Heat-wave visits by race x income quartile\n")
    f.write(q5.to_string(index=False) + "\n")

print("\nDone. Results saved to results/traditional_query_results.txt")
