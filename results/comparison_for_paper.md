# Data Fabric vs. Traditional ETL: A Comparison for the Paper

---

## Side-by-Side Comparison Table

| Dimension | Traditional ETL (Python/pandas) | AlgebraicRelations DataFabric (Julia) |
|---|---|---|
| **Lines of code** | 249 executable lines | 244 executable lines (3-source) / 369 (5-source) |
| **Setup vs. query ratio** | ~155 lines setup, ~94 query | ~140 lines setup, ~104 query |
| **Join specification** | Repeated at every query (`on=`, `left_on=`, `right_on=`) | Declared once via `add_fk!(fabric, src, tgt, :T!col => :U!col)` |
| **Column name knowledge** | Hard-coded at every merge; silently wrong if mismatch | Registered in catalog; `only()` raises error on ambiguity |
| **Schema validation** | None — pandas merges on any column name | `@present` schema enforced; attribute types checked at `add_part!` |
| **Mismatched join keys** | Produces all-NaN column, no error | Catalog FK validates both endpoints exist before registration |
| **Type coercion** | Manual per column (int32→int64, str dates, bool CSV values) | Julia's type parameter list on `@acset_type` enforces types at load time |
| **Adding a 6th source** | Rebuild master join table; audit all 5 queries for side effects | `add_source!` + `add_fk!`; existing queries unchanged |
| **Cross-source provenance** | Lost in wide master table (25+ columns, no source tags) | `subpart(person_acset, ...)` vs `subpart(climate_acset, ...)` is explicit |
| **Query routing** | Analyst knows which DataFrame each column lives in | `incident(fabric, val, :col)` resolves source automatically via catalog |
| **Silent failure mode** | `merge(how='left')` propagates NaN; analyst must `dropna()` manually | `incident()` returns empty vector; `isempty()` check is explicit |
| **Reproducibility** | Column rename in source → silent wrong results downstream | Column rename → catalog lookup fails at load time, not at query time |
| **Backend portability** | Tied to DuckDB + pandas; SQLite or Spark requires rewrite | `InMemory(acset)` swappable with `DBSource` or future backends |

---

## Code Comparison: Adding a 6th Source

### Traditional (Python) — must touch existing query logic

```python
# Adding a hospital capacity source requires:

# 1. Add new load block (new code)
hospital_df = pd.read_csv("data/hospital_capacity.csv")

# 2. Modify the master join (touches existing code — risk of breaking Q1–Q5)
master = master.merge(
    hospital_df.rename(columns={"facility_zip": "zip"}),  # must know zip = zip
    on="zip",
    how="left",
)
# Now master has 30+ columns. Q1–Q4 DataFrames are unchanged but carry extra
# columns that may shadow or collide with existing names.

# 3. Write new query (new code)
q6 = master.groupby("hospital_tier")["visit_occurrence_id"].count()
```

### Fabric (Julia) — existing queries never touched

```julia
# Adding a hospital capacity source:

# 1. Define schema (new code)
@present SchHospital(FreeSchema) begin
    Hospital::Ob; Zip::AttrType; Tier::AttrType
    hosp_zip::Attr(Hospital, Zip); hosp_tier::Attr(Hospital, Tier)
end
@acset_type HospitalData(SchHospital, index=[:hosp_zip])

# 2. Add source + FK (new code — existing fabric unchanged)
hosp_src = add_source!(fabric, InMemory(hospital_acset), :Hospital)
add_fk!(fabric, location_src_id, hosp_src, :Location!zip => :Hospital!hosp_zip)

# 3. Write new query (new code — Q1–Q5 still run identically)
q6 = [incident(fabric, zip_val, :hosp_zip) for zip_val in all_zips]
```

---

## Code Comparison: A Single Join Step

### Traditional (Python)
```python
# Location → Census join.
# Must know:
#   - Location has a column called "county" (after our manual stripping)
#   - Census calls the same column "county_name"
#   - These represent the same concept but have different names
#   - merge() will silently produce NaN if county string differs by whitespace
visit_full = visit_person_loc.merge(
    census_raw.rename(columns={"county_name": "county"}),
    on="county",
    how="left",
)
# If census is later updated to call this column "cnty_name", this line
# produces 0 matches and NaN results — no error is raised.
```

### Fabric (Julia)
```julia
# Location → Census FK, declared once at fabric-build time.
# The catalog knows loc_county ≠ county_name are the same semantic key.
add_fk!(fabric, location_src_id, census_src_id,
    :Location!loc_county => :Census!county_name)

# At query time, traversal is a single incident() call:
c_rows = incident(census_acset, county, :county_name)
# If county_name is renamed, catalog registration fails at fabric-build time
# (not silently at query time).
```

---

## Suggested Paper Text (2–3 paragraphs)

### Paragraph 1 — Motivation (problem statement)

> Multi-source health research analyses typically proceed through a manually constructed ETL pipeline: data are extracted from heterogeneous backends (relational databases, flat files, REST APIs), type-coerced to a common representation, and joined into a single wide DataFrame prior to querying. While this approach is familiar to most health informatics practitioners, it carries structural limitations that compound as the number of sources grows. Join keys must be specified at every query site, schema assumptions are implicit rather than declared, and the wide master table obscures the provenance of individual attributes. In our case study—linking OMOP CDM visit records, NOAA climate observations, and ACS census demographics—the traditional pipeline required four sequential DataFrame merges with explicit column renames at each step, manual Boolean coercion for heat-wave flags, and a `dropna()` guard to silently discard the 93% of visits whose location could not be matched to a census county. None of these failure modes raised exceptions; all required domain knowledge to diagnose.

### Paragraph 2 — Fabric Approach (contrast)

> The AlgebraicRelations DataFabric addresses these limitations through a categorical formalism. Each data source is described by a schema (`@present`/`@acset_type`) that declares attribute names and types as first-class objects. Foreign-key relationships between sources are registered once (`add_fk!`) in a shared catalog, which stores each relationship as a directed edge in the DataSourceGraph. Queries then use a uniform interface—`incident(fabric, val, :col)` to find matching rows, `subpart(acset, rows, :col)` to read attributes—regardless of which source holds the target column. When we extended the three-source fabric (Person + Visit + Climate) to five sources (adding Location and Census), no existing query code changed; only the new schema definitions and two additional `add_fk!` calls were required. The total setup overhead was comparable to the traditional pipeline (≈140 lines vs. ≈155 lines), but the per-query logic was structurally isolated from data loading.

### Paragraph 3 — Limitations and Scope

> Several caveats are warranted. First, the line-count comparison is broadly similar: 249 executable lines for the traditional pipeline vs. 244–369 for the fabric approach (three- vs. five-source configurations). The fabric's advantage lies not in brevity but in the locality of change: adding a source perturbs only two declarations rather than a central merge table that all queries share. Second, the fabric approach demands upfront investment in schema definitions that may feel unfamiliar to practitioners accustomed to schema-on-read workflows; the `@present`/`@acset_type` DSL requires familiarity with Catlab.jl conventions. Third, our prototype operates exclusively over in-memory ACSets; the AlgebraicRelations library also supports database backends (`DBSource`), but switching backends for production-scale cohorts was out of scope here. Within these constraints, the fabric model provides a principled separation between *data structure* (schemas and FK edges) and *query logic* (incident/subpart traversals), which we argue reduces the cognitive overhead of multi-source health research and improves reproducibility when upstream sources change.

---

## Quantitative Summary for Paper

```
Setup code (data loading + joining):
  Traditional ETL:        ~155 lines  (load + merge + type coerce + normalize)
  DataFabric:             ~140 lines  (load + schema defs + add_source! + add_fk!)

Per-query code (after setup):
  Traditional ETL:        ~19 lines/query  (repeated merge + filter + groupby)
  DataFabric:             ~21 lines/query  (incident traversal + DataFrames aggregation)

Cost of adding 1 new source:
  Traditional ETL:        ~15 lines new + modify 1 central merge (touches all queries)
  DataFabric:             ~20 lines new (schema + add_source! + add_fk!) + 0 query changes

Silent failure modes (no exception raised):
  Traditional ETL:        4 identified (column rename, wrong merge key,
                          NaN propagation, bool coercion)
  DataFabric:             0 (catalog validates FK endpoints at registration;
                          type mismatch fails at add_part!)
```
