# download_noaa_climate.py
# Downloads real NOAA GHCND daily weather data for 5 MA stations, summer 2024.
# Run: pip install requests pandas && python scripts/download_noaa_climate.py
# Output: results/ma_climate_summer2024_REAL.csv
# You need a free API token from https://www.ncdc.noaa.gov/cdo-web/token

import os
import sys
import time
import math
import requests
import pandas as pd
from datetime import datetime, date

TOKEN = os.environ.get("NOAA_CDO_TOKEN", "YOUR_TOKEN_HERE")

START_DATE = "2024-06-01"
END_DATE   = "2024-08-31"

STATIONS = [
    "GHCND:USW00014739",   # Boston Logan
    "GHCND:USW00094746",   # Worcester Regional
    "GHCND:USW00014702",   # Bedford Hanscom Field
    "GHCND:USW00094726",   # New Bedford Municipal
    "GHCND:USW00014775",   # Westfield Barnes Regional
]

# mean summer dew point (F) per station, from NOAA 1981-2010 normals
# used for heat index calculation when actual RH isn't available
STATION_DEWPOINT_F = {
    "GHCND:USW00014739": 62.0,
    "GHCND:USW00094746": 59.0,
    "GHCND:USW00014702": 60.0,
    "GHCND:USW00094726": 62.0,
    "GHCND:USW00014775": 59.0,
}

BASE_URL = "https://www.ncdc.noaa.gov/cdo-web/api/v2"
HEADERS  = {"token": TOKEN}


def relative_humidity_from_dewpoint(T_f, Td_f):
    """Magnus formula to get RH from dry-bulb and dew-point temps (both in F)."""
    T_c  = (T_f  - 32) * 5 / 9
    Td_c = (Td_f - 32) * 5 / 9
    a, b = 17.625, 243.04
    gamma_Td = a * Td_c / (b + Td_c)
    gamma_T  = a * T_c  / (b + T_c)
    rh = 100.0 * math.exp(gamma_Td - gamma_T)
    return max(5.0, min(100.0, rh))


def heat_index_f(T_f, rh):
    """Rothfusz (1990) regression for heat index in F."""
    if T_f < 80.0:
        return T_f

    hi = (
        -42.379
        + 2.04901523  * T_f
        + 10.14333127 * rh
        - 0.22475541  * T_f  * rh
        - 6.83783e-3  * T_f  * T_f
        - 5.481717e-2 * rh   * rh
        + 1.22874e-3  * T_f  * T_f * rh
        + 8.5282e-4   * T_f  * rh  * rh
        - 1.99e-6     * T_f  * T_f * rh * rh
    )

    if rh < 13 and 80 <= T_f <= 112:
        hi -= ((13 - rh) / 4) * ((17 - abs(T_f - 95)) / 17) ** 0.5
    elif rh > 85 and 80 <= T_f <= 87:
        hi += ((rh - 85) / 10) * ((87 - T_f) / 5)

    return hi


def check_token():
    if TOKEN == "YOUR_TOKEN_HERE":
        print("ERROR: Set TOKEN at top of script or env var NOAA_CDO_TOKEN")
        print("       Get one free at: https://www.ncdc.noaa.gov/cdo-web/token")
        sys.exit(1)


def api_get(endpoint, params):
    """GET from CDO v2 with retry on 429/503."""
    url = f"{BASE_URL}/{endpoint}"
    for attempt in range(3):
        r = requests.get(url, headers=HEADERS, params=params, timeout=30)
        if r.status_code == 429:
            print("    [rate limit] waiting 10s...")
            time.sleep(10)
            continue
        if r.status_code == 503:
            print("    [service unavailable] waiting 30s...")
            time.sleep(30)
            continue
        r.raise_for_status()
        return r.json()
    raise RuntimeError(f"CDO API failed after 3 attempts: {url}")


def fetch_station_metadata(station_id):
    data = api_get(f"stations/{station_id}", {})
    return {
        "station_id":   station_id,
        "station_name": data.get("name", "Unknown"),
        "latitude":     float(data.get("latitude",  0.0)),
        "longitude":    float(data.get("longitude", 0.0)),
    }


def fetch_daily_data(station_id, start, end):
    """Fetch TMAX, TMIN, PRCP for one station. GHCND returns tenths of C/mm."""
    results = []
    params = {
        "datasetid":  "GHCND",
        "stationid":  station_id,
        "datatypeid": "TMAX,TMIN,PRCP",
        "startdate":  start,
        "enddate":    end,
        "limit":      1000,
        "offset":     1,
    }

    while True:
        data = api_get("data", params)
        batch = data.get("results", [])
        if not batch:
            break
        results.extend(batch)
        meta   = data.get("metadata", {}).get("resultset", {})
        total  = int(meta.get("count",  0))
        limit  = int(meta.get("limit",  1000))
        offset = int(meta.get("offset", 1))
        if offset + limit > total:
            break
        params["offset"] = offset + limit
        time.sleep(0.2)

    return results


def download_ma_climate():
    check_token()

    print("NOAA GHCND Download - MA Summer 2024")
    print(f"  Stations:   {len(STATIONS)}")
    print(f"  Date range: {START_DATE} to {END_DATE}")

    all_records = []

    for station_id in STATIONS:
        print(f"\n  Fetching metadata: {station_id}")
        meta = fetch_station_metadata(station_id)
        print(f"    Name:  {meta['station_name']}")
        print(f"    LatLon: {meta['latitude']}, {meta['longitude']}")

        print(f"  Fetching daily data (TMAX/TMIN/PRCP)...")
        raw = fetch_daily_data(station_id, START_DATE, END_DATE)
        print(f"    {len(raw)} raw records received")

        # pivot to one row per (date, station)
        by_date = {}
        for rec in raw:
            d = rec["date"][:10]
            by_date.setdefault(d, {"date": d, **meta})
            dtype = rec["datatype"]
            val   = rec.get("value")
            if val is None:
                continue
            # convert raw GHCND units (tenths-C, tenths-mm)
            if dtype == "TMAX":
                by_date[d]["tmax_c"] = val / 10.0
                by_date[d]["tmax"]   = val / 10.0 * 9 / 5 + 32
            elif dtype == "TMIN":
                by_date[d]["tmin_c"] = val / 10.0
                by_date[d]["tmin"]   = val / 10.0 * 9 / 5 + 32
            elif dtype == "PRCP":
                by_date[d]["precip_mm"] = val / 10.0
                by_date[d]["precip"]    = val / 10.0 / 25.4

        all_records.extend(by_date.values())
        time.sleep(0.5)

    if not all_records:
        raise RuntimeError("No records downloaded. Check your token.")

    df = pd.DataFrame(all_records)
    df["date"] = pd.to_datetime(df["date"]).dt.date

    # tavg = mean of tmax and tmin
    df["tavg"] = (df["tmax"] + df["tmin"]) / 2.0

    # heat index from tmax + climatological dew point
    def compute_hi(row):
        td = STATION_DEWPOINT_F.get(row["station_id"], 62.0)
        rh = relative_humidity_from_dewpoint(row["tmax"], td)
        return heat_index_f(row["tmax"], rh)

    df["heat_index"] = df.apply(compute_hi, axis=1)

    # heat wave = heat index >= 90F at this station on this day
    HI_THRESHOLD = 90.0
    df["heat_wave"] = df["heat_index"] >= HI_THRESHOLD

    # check for missing dates
    expected_dates = pd.date_range(START_DATE, END_DATE).date
    for sid in STATIONS:
        sub = df[df["station_id"] == sid]
        missing = set(expected_dates) - set(sub["date"])
        if missing:
            print(f"\n  WARNING: {len(missing)} missing dates for {sid}:")
            for d in sorted(missing)[:10]:
                print(f"    {d}")

    out_cols = [
        "date", "station_id", "station_name",
        "latitude", "longitude",
        "tmax", "tmin", "tavg",
        "heat_index", "precip", "heat_wave",
    ]
    for col in out_cols:
        if col not in df.columns:
            df[col] = None
    df = df[out_cols].sort_values(["date", "station_id"]).reset_index(drop=True)

    return df


if __name__ == "__main__":
    import pathlib

    pathlib.Path("results").mkdir(exist_ok=True)
    out_path = "results/ma_climate_summer2024_REAL.csv"

    df = download_ma_climate()

    print("DOWNLOAD COMPLETE")
    print(f"  Total records:     {len(df):,}")
    print(f"  Stations:          {df['station_id'].nunique()}")
    print(f"  Date range:        {df['date'].min()} to {df['date'].max()}")
    print(f"  TMAX range (F):    {df['tmax'].min():.1f} - {df['tmax'].max():.1f}")
    print(f"  TMIN range (F):    {df['tmin'].min():.1f} - {df['tmin'].max():.1f}")
    print(f"  Heat index range:  {df['heat_index'].min():.1f} - {df['heat_index'].max():.1f}")
    print(f"  Heat wave days:    {df['heat_wave'].sum()} station-days "
          f"({df[df['heat_wave']]['date'].nunique()} unique dates)")
    print(f"  Precip missing:    {df['precip'].isna().sum()} records")

    print("\n  Station coverage:")
    for sid in STATIONS:
        sub = df[df["station_id"] == sid]
        name = sub["station_name"].iloc[0] if len(sub) else "?"
        print(f"    {sid}  {len(sub):3d} days  {name}")

    print("\n  Sample rows:")
    print(df.head(5).to_string(index=False))

    df.to_csv(out_path, index=False)
    print(f"\nSaved to {out_path}")
