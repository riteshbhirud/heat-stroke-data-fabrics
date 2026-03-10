# create_ma_census_data.jl
# Generates census CSV with hardcoded ACS values for initial testing.
# For real data downloaded from Census API, use download_acs_census.py instead.
# Run: julia --project=. scripts/create_ma_census_data.jl

using DataFrames, CSV

census_data = DataFrame(
    county_fips   = ["25001","25003","25005","25007","25009",
                     "25011","25013","25015","25017","25019",
                     "25021","25023","25025","25027"],
    county_name   = ["Barnstable","Berkshire","Bristol","Dukes","Essex",
                     "Franklin","Hampden","Hampshire","Middlesex","Nantucket",
                     "Norfolk","Plymouth","Suffolk","Worcester"],
    total_pop     = [217992, 127328, 572741, 17535, 828785,
                      70963, 470258, 162022, 1632002, 14255,
                     706775, 524074, 797382, 852171],
    median_income = [76766, 58872, 71163, 79487, 84262,
                     61736, 54926, 68932, 100512, 101695,
                    104984, 87007,  73126, 76184],
    pct_white     = [0.937, 0.872, 0.785, 0.820, 0.715,
                     0.928, 0.610, 0.852, 0.698, 0.771,
                     0.791, 0.889, 0.427, 0.773],
    pct_black     = [0.023, 0.053, 0.034, 0.090, 0.032,
                     0.014, 0.142, 0.042, 0.047, 0.038,
                     0.050, 0.037, 0.224, 0.072],
    pct_asian     = [0.015, 0.022, 0.025, 0.013, 0.043,
                     0.011, 0.022, 0.041, 0.113, 0.009,
                     0.083, 0.022, 0.094, 0.041],
    pct_hispanic  = [0.033, 0.048, 0.140, 0.067, 0.196,
                     0.043, 0.202, 0.060, 0.110, 0.155,
                     0.054, 0.033, 0.228, 0.100],
    pct_owner_occ = [0.698, 0.634, 0.617, 0.655, 0.594,
                     0.659, 0.476, 0.534, 0.574, 0.558,
                     0.672, 0.762, 0.318, 0.618]
)

# assign income quartiles
sorted_income = sort(census_data.median_income)
q1_cut = sorted_income[4]
q2_cut = sorted_income[7]
q3_cut = sorted_income[11]

census_data.income_quartile = map(census_data.median_income) do inc
    if inc <= q1_cut; "Q1 (lowest)"
    elseif inc <= q2_cut; "Q2"
    elseif inc <= q3_cut; "Q3"
    else "Q4 (highest)"
    end
end

mkpath("results")
out_path = "results/ma_county_census_2022.csv"
CSV.write(out_path, census_data)
println("Wrote $(nrow(census_data)) MA county records to $out_path")

println("\nIncome quartile distribution:")
for q in ["Q1 (lowest)", "Q2", "Q3", "Q4 (highest)"]
    rows = filter(r -> r.income_quartile == q, eachrow(census_data))
    counties = join([r.county_name for r in rows], ", ")
    inc_range = extrema([r.median_income for r in rows])
    println("  $q  \$$(inc_range[1])-\$$(inc_range[2])  ->  $counties")
end
