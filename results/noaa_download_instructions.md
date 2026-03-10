# NOAA NCEI Download Instructions — MA Climate Summer 2024

Two methods: **Web UI** (Method 1, preferred if you want point-and-click)
and **Python API** (Method 2, fully automated).

---

## METHOD 1 — Web Download via Climate Data Online

### Step 1 — Go to the CDO search page
URL: **https://www.ncei.noaa.gov/cdo-web/search**

Under "Select a Dataset" choose: **Daily Summaries**
Under "Select Date Range" enter: **2024-06-01** to **2024-08-31**
Under "Search For" choose: **Stations**

### Step 2 — Add each station by ID
In the station search box, paste each ID exactly, click "ADD TO CART":

| Station ID | Name |
|---|---|
| `USW00014739` | BOSTON, MA US (Logan Airport) |
| `USW00094746` | WORCESTER REGIONAL AIRPORT, MA US |
| `USW00014765` | BEDFORD HANSCOM FIELD, MA US |
| `USW00054767` | NEW BEDFORD REGIONAL AP, MA US |
| `USW00094701` | SPRINGFIELD WESTOVER METROPOLITAN AP, MA US |

> **Tip**: In the station search, type just the number without GHCND prefix.
> After adding each one, confirm the cart shows 5 stations before continuing.

### Step 3 — Proceed to cart
Click the cart icon (top right) → **"Proceed to Cart"**

### Step 4 — Select output options
- **Output format**: Custom GHCND-CSV
- **Units**: Standard (Fahrenheit, inches)
- **Select data types** (click "Custom Options"):
  - ☑ TMAX (Maximum temperature)
  - ☑ TMIN (Minimum temperature)
  - ☑ PRCP (Precipitation)
  - ☑ TAVG (Average temperature) — check availability; may be empty for some stations
  - ☑ Station Name
  - ☑ Geographic Location (Lat/Lon)

### Step 5 — Submit order
Enter your email and click **"Submit Order"**.
NOAA will email you a download link within ~20 minutes (usually under 2 minutes).

### Step 6 — Download and inspect
The ZIP contains one CSV. Its columns will be:

```
STATION, NAME, LATITUDE, LONGITUDE, ELEVATION, DATE, PRCP, TMAX, TMIN, TAVG
```

> **Important**: Web download returns values already in Fahrenheit (°F) and
> inches when you select "Standard" units. The Python API returns raw tenths
> of Celsius — different! If you use the web CSV, do NOT divide by 10.

### Step 7 — Rename to match fabric schema
Run this one-liner after downloading:

```python
import pandas as pd

df = pd.read_csv("downloaded_file.csv")

# Rename to match the fabric CSV schema
df = df.rename(columns={
    "STATION":   "station_id",
    "NAME":      "station_name",
    "LATITUDE":  "latitude",
    "LONGITUDE": "longitude",
    "DATE":      "date",
    "TMAX":      "tmax",
    "TMIN":      "tmin",
    "TAVG":      "tavg",
    "PRCP":      "precip",
})

# Filter to only our 5 stations and date range
df["date"] = pd.to_datetime(df["date"]).dt.date
df = df[df["date"].between(
    pd.to_datetime("2024-06-01").date(),
    pd.to_datetime("2024-08-31").date()
)]

# Compute heat index and heat_wave (see download_noaa_climate.py for functions)
# ... or leave heat_index = tavg as a placeholder until you have humidity data

df.to_csv("results/ma_climate_summer2024_REAL.csv", index=False)
```

---

## METHOD 2 — Python API Download (Automated)

### Step 2a — Get a free API token
1. Go to **https://www.ncdc.noaa.gov/cdo-web/token**
2. Enter your email address and click "Submit"
3. Check your email — token arrives within minutes
4. It looks like: `ABcDEfGhIjKlMnOpQrStUvWxYz`

### Step 2b — Run the download script
```bash
# Set your token (or edit TOKEN= in the script directly)
export NOAA_CDO_TOKEN="your_token_here"

# Run the downloader
python scripts/download_noaa_climate.py
```

The script will:
1. Verify your token works
2. Fetch station metadata (name, lat/lon)
3. Download TMAX, TMIN, PRCP for each of the 5 stations
4. Convert tenths-°C → °F, tenths-mm → inches
5. Compute TAVG = (TMAX+TMIN)/2
6. Estimate heat index via NOAA Rothfusz formula
7. Flag heat-wave days (heat index ≥ 90°F)
8. Save to `results/ma_climate_summer2024_REAL.csv`
9. Report a QC summary and attribution text for your paper

Expected runtime: ~60 seconds (one API call per station with polite rate limiting).

### Verify the API is reachable first
```bash
curl -H "token: YOUR_TOKEN_HERE" \
  "https://www.ncdc.noaa.gov/cdo-web/api/v2/datasets" | python -m json.tool | head -20
```
Should return a JSON list of datasets. If it returns a 503 or HTML error page,
the CDO API is down — use the web download (Method 1) instead.

---

## METHOD 3 — Direct Individual Station Downloads

If both methods above fail, each station's full GHCND file is available
via NOAA's FTP/HTTP without authentication:

```
https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/USW00014739.csv.gz
https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/USW00094746.csv.gz
https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/USW00014765.csv.gz
https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/USW00054767.csv.gz
https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/USW00094701.csv.gz
```

These files contain the **entire station history** (all years). Filter to 2024.
The format is fixed-width CSV with columns: ID, DATE, ELEMENT, VALUE, M-FLAG, Q-FLAG, S-FLAG, OBS-TIME

```python
import pandas as pd

station_map = {
    "USW00014739": "Boston Logan",
    "USW00094746": "Worcester Regional",
    "USW00014765": "Hanscom Field",
    "USW00054767": "New Bedford Regional",
    "USW00094701": "Springfield",
}
lat_lon = {   # approximate — exact from API
    "USW00014739": (42.3606, -71.0106),
    "USW00094746": (42.2681, -71.8731),
    "USW00014765": (42.4681, -71.2900),
    "USW00054767": (41.6731, -70.9592),
    "USW00094701": (42.1958, -72.5356),
}

dfs = []
for sid, name in station_map.items():
    url = f"https://www.ncei.noaa.gov/pub/data/ghcn/daily/by_station/{sid}.csv.gz"
    print(f"Downloading {name}...")
    raw = pd.read_csv(url, compression="gzip", header=None,
                      names=["id","date","element","value","mflag","qflag","sflag","obstime"])
    # Filter to summer 2024 and elements we need
    raw = raw[
        (raw["date"] >= 20240601) &
        (raw["date"] <= 20240831) &
        (raw["element"].isin(["TMAX","TMIN","PRCP"]))
    ]
    # Pivot to wide format
    wide = raw.pivot_table(index="date", columns="element", values="value", aggfunc="first")
    wide = wide.reset_index()
    wide["date"] = pd.to_datetime(wide["date"].astype(str)).dt.date
    wide["station_id"]   = f"GHCND:{sid}"
    wide["station_name"] = name
    wide["latitude"]     = lat_lon[sid][0]
    wide["longitude"]    = lat_lon[sid][1]
    # Unit conversion: tenths-°C → °F; tenths-mm → inches
    for col in ["TMAX","TMIN"]:
        if col in wide.columns:
            wide[col] = wide[col] / 10.0 * 9 / 5 + 32
    if "PRCP" in wide.columns:
        wide["PRCP"] = wide["PRCP"] / 10.0 / 25.4
    wide = wide.rename(columns={"TMAX":"tmax","TMIN":"tmin","PRCP":"precip"})
    wide["tavg"] = (wide["tmax"] + wide["tmin"]) / 2.0
    dfs.append(wide)

df = pd.concat(dfs, ignore_index=True)
df.to_csv("results/ma_climate_summer2024_REAL.csv", index=False)
print(f"Saved {len(df)} records.")
```

---

## Expected Output

The CSV will have these columns (same schema as the synthetic file):

| Column | Type | Source | Example |
|--------|------|--------|---------|
| `date` | YYYY-MM-DD | GHCND | 2024-06-15 |
| `station_id` | string | GHCND | GHCND:USW00014739 |
| `station_name` | string | GHCND metadata | BOSTON, MA US |
| `latitude` | float | GHCND metadata | 42.3606 |
| `longitude` | float | GHCND metadata | -71.0106 |
| `tmax` | float (°F) | GHCND TMAX ÷ 10 × 9/5 + 32 | 91.4 |
| `tmin` | float (°F) | GHCND TMIN ÷ 10 × 9/5 + 32 | 68.0 |
| `tavg` | float (°F) | (tmax+tmin)/2 | 79.7 |
| `heat_index` | float (°F) | Rothfusz (1990) | 96.2 |
| `precip` | float (in) | GHCND PRCP ÷ 10 ÷ 25.4 | 0.12 |
| `heat_wave` | bool | heat_index ≥ 90°F | true |

Expected row count: 5 stations × 92 days = **460 rows** (matching synthetic dataset).

---

## Notes on Heat Index for a Research Paper

**What GHCND provides**: TMAX, TMIN, PRCP only — no humidity.

**Why this matters**: Heat index = f(temperature, relative humidity). Without
actual humidity measurements, the computed heat index is an estimate.

**What you should say in Methods**:
> "Heat index was estimated using the Rothfusz (1990) regression applied to
> daily maximum temperature and mean summer dew point temperature obtained
> from NOAA 1981-2010 Climate Normals for each station."

**If reviewers require actual humidity data**, use the NOAA Local Climatological
Data (LCD) hourly dataset via:
```
https://www.ncei.noaa.gov/access/services/data/v1?
  dataset=local-climatological-data
  &stations=72509014739    (Boston Logan USAF/WBAN ID)
  &startDate=2024-06-01T00:00:00
  &endDate=2024-08-31T23:59:59
  &dataTypes=HourlyDewPointTemperature,HourlyDryBulbTemperature
  &format=csv
```
Aggregate hourly dew point to daily mean, compute true RH, then apply Rothfusz.
