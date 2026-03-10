# download_acs_census.py
# Downloads ACS 2022 5-year estimates for all 14 MA counties from Census Bureau API.
# Run: python scripts/download_acs_census.py
# Output: results/ma_census_acs2022_REAL.csv

import urllib.request
import json
import csv
import os
import sys
from datetime import date

API_KEY = os.environ.get("CENSUS_API_KEY", "")
BASE_URL = "https://api.census.gov/data/2022/acs/acs5"
STATE_FIPS = "25"  # Massachusetts
OUTPUT_PATH = "results/ma_census_acs2022_REAL.csv"

# ACS table variables
INCOME_VARS = ["B19013_001E"]
RACE_VARS = [
    "B02001_001E", "B02001_002E", "B02001_003E", "B02001_004E",
    "B02001_005E", "B02001_006E", "B02001_007E", "B02001_008E",
]
HISPANIC_VARS = ["B03003_001E", "B03003_002E", "B03003_003E"]
TENURE_VARS = ["B25003_001E", "B25003_002E", "B25003_003E"]

ALL_VARS = INCOME_VARS + RACE_VARS + HISPANIC_VARS + TENURE_VARS

# all 14 MA counties (for verification)
MA_COUNTY_FIPS = {
    "001": "Barnstable County", "003": "Berkshire County",
    "005": "Bristol County",    "007": "Dukes County",
    "009": "Essex County",      "011": "Franklin County",
    "013": "Hampden County",    "015": "Hampshire County",
    "017": "Middlesex County",  "019": "Nantucket County",
    "021": "Norfolk County",    "023": "Plymouth County",
    "025": "Suffolk County",    "027": "Worcester County",
}


def fetch_acs(variables, state, key=""):
    var_str = "NAME," + ",".join(variables)
    url = (
        f"{BASE_URL}"
        f"?get={var_str}"
        f"&for=county:*"
        f"&in=state:{state}"
    )
    if key:
        url += f"&key={key}"

    print(f"  GET {url[:120]}{'...' if len(url) > 120 else ''}")

    try:
        with urllib.request.urlopen(url, timeout=30) as resp:
            data = json.loads(resp.read().decode())
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        raise RuntimeError(f"HTTP {e.code} from Census API.\nURL: {url}\nBody: {body[:500]}") from e

    headers = data[0]
    rows = [dict(zip(headers, row)) for row in data[1:]]
    return rows


def safe_int(val, default=-1):
    try:
        v = int(val)
        return default if v < 0 else v
    except (TypeError, ValueError):
        return default


def main():
    print("ACS 2022 5-Year Estimates - Massachusetts Counties")

    if not API_KEY:
        print("  Note: No API key set. Queries will work but are rate-limited.")
        print("  Get a free key: https://api.census.gov/data/key_signup.html\n")
    else:
        print(f"  API key: {API_KEY[:6]}...{API_KEY[-4:]}\n")

    print("[1/4] Fetching B19013 (Median Household Income)...")
    income_rows = fetch_acs(INCOME_VARS, STATE_FIPS, API_KEY)
    income_by_county = {r["county"]: r for r in income_rows}
    print(f"  Got {len(income_rows)} counties")

    print("[2/4] Fetching B02001 (Race)...")
    race_rows = fetch_acs(RACE_VARS, STATE_FIPS, API_KEY)
    race_by_county = {r["county"]: r for r in race_rows}
    print(f"  Got {len(race_rows)} counties")

    print("[3/4] Fetching B03003 (Hispanic or Latino Origin)...")
    hisp_rows = fetch_acs(HISPANIC_VARS, STATE_FIPS, API_KEY)
    hisp_by_county = {r["county"]: r for r in hisp_rows}
    print(f"  Got {len(hisp_rows)} counties")

    print("[4/4] Fetching B25003 (Housing Tenure)...")
    tenure_rows = fetch_acs(TENURE_VARS, STATE_FIPS, API_KEY)
    tenure_by_county = {r["county"]: r for r in tenure_rows}
    print(f"  Got {len(tenure_rows)} counties")

    print("\nCombining tables...")
    all_county_fips = sorted(income_by_county.keys())

    output_rows = []
    for fips in all_county_fips:
        ir = income_by_county.get(fips, {})
        rr = race_by_county.get(fips, {})
        hr = hisp_by_county.get(fips, {})
        tr = tenure_by_county.get(fips, {})

        # strip ", Massachusetts" and " County" to match OMOP loc_county
        full_name = ir.get("NAME", f"County FIPS {fips}")
        county_name_full = full_name.replace(", Massachusetts", "").strip()
        county_name = county_name_full.removesuffix(" County").strip()

        total_pop     = safe_int(rr.get("B02001_001E"))
        white_pop     = safe_int(rr.get("B02001_002E"))
        black_pop     = safe_int(rr.get("B02001_003E"))
        aian_pop      = safe_int(rr.get("B02001_004E"))
        asian_pop     = safe_int(rr.get("B02001_005E"))
        nhpi_pop      = safe_int(rr.get("B02001_006E"))
        other_pop     = safe_int(rr.get("B02001_007E"))
        two_more_pop  = safe_int(rr.get("B02001_008E"))
        other_combined = sum(x for x in [aian_pop, nhpi_pop, other_pop, two_more_pop] if x >= 0)

        hispanic_pop     = safe_int(hr.get("B03003_003E"))
        non_hispanic_pop = safe_int(hr.get("B03003_002E"))

        owner_occupied  = safe_int(tr.get("B25003_002E"))
        renter_occupied = safe_int(tr.get("B25003_003E"))

        median_income = safe_int(ir.get("B19013_001E"))
        total_housing = owner_occupied + renter_occupied

        row = {
            "county_fips":        f"25{fips}",
            "county_name":        county_name,
            "total_pop":          total_pop,
            "median_income":      median_income,
            "pct_white":          round(white_pop / total_pop, 4) if total_pop > 0 else 0,
            "pct_black":          round(black_pop / total_pop, 4) if total_pop > 0 else 0,
            "pct_asian":          round(asian_pop / total_pop, 4) if total_pop > 0 else 0,
            "pct_hispanic":       round(hispanic_pop / total_pop, 4) if total_pop > 0 else 0,
            "pct_owner_occ":      round(owner_occupied / total_housing, 4) if total_housing > 0 else 0,
            "income_quartile":    "",
            "white_pop":          white_pop,
            "black_pop":          black_pop,
            "asian_pop":          asian_pop,
            "other_pop":          other_combined,
            "hispanic_pop":       hispanic_pop,
            "non_hispanic_pop":   non_hispanic_pop,
            "owner_occupied":     owner_occupied,
            "renter_occupied":    renter_occupied,
            "aian_pop":           aian_pop,
            "nhpi_pop":           nhpi_pop,
            "some_other_race_pop": other_pop,
            "two_or_more_races_pop": two_more_pop,
            "county_name_full":   county_name_full,
            "acs_year":           2022,
            "acs_series":         "5-year",
            "source":             "U.S. Census Bureau ACS",
            "retrieved_date":     str(date.today()),
        }
        output_rows.append(row)

    # assign income quartiles (Q1=lowest ... Q4=highest)
    sorted_rows = sorted(output_rows, key=lambda r: r["median_income"])
    n = len(sorted_rows)
    labels = ["Q1 (lowest)", "Q2", "Q3", "Q4 (highest)"]
    boundaries = [0, round(n * 0.25), round(n * 0.50), round(n * 0.75), n]
    for q_idx in range(4):
        for i in range(boundaries[q_idx], boundaries[q_idx + 1]):
            sorted_rows[i]["income_quartile"] = labels[q_idx]
    for r in output_rows:
        if not r["income_quartile"]:
            r["income_quartile"] = "Q4 (highest)"

    # write CSV
    os.makedirs("results", exist_ok=True)
    fieldnames = list(output_rows[0].keys())
    with open(OUTPUT_PATH, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(output_rows)

    # print summary
    print(f"Output: {OUTPUT_PATH}  ({len(output_rows)} rows)")
    print(f"\n{'County':<20} {'Quartile':<14} {'Income':>10} {'Pop':>9} {'White%':>7} {'Hispanic%':>10} {'Owner%':>7}")
    for r in sorted(output_rows, key=lambda x: -x["median_income"]):
        pop = r["total_pop"]
        print(
            f"{r['county_name']:<20} "
            f"{r['income_quartile']:<14} "
            f"${r['median_income']:>9,} "
            f"{pop:>9,} "
            f"{100*r['pct_white']:>6.1f}% "
            f"{100*r['pct_hispanic']:>9.1f}% "
            f"{100*r['pct_owner_occ']:>6.1f}%"
        )


if __name__ == "__main__":
    main()
