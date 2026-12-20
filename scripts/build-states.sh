#!/usr/bin/env bash
# Rebuild data/state-lines.geojson: the borders the lower 48 states and DC
# share with one another, and the outside edge of the lower 48 (the national
# borders and the coasts), drawn over both views so a reader can tell where a
# watershed or a stretch of raster sits.
#
# Each pair of touching states contributes the intersection of their outlines,
# as in the sustainable-fsa LFP Explorer (its style/county/county.js meshes
# objects.states with a !== b); one more feature, pair "outline", is the
# boundary of all 49 dissolved, so the edge is drawn the same way as the
# borders inside it. Islands under 1 km², about one SNODAS cell, are left out
# of the outline: the grid can't show them, and they would add 300-odd rings.
# Census cartographic boundaries are generalized from one topology, so the
# shared edges coincide and dissolve cleanly. Simplified to 0.005°. Needs
# GDAL with SQLite/SpatiaLite.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
out="${1:-$here/data/state-lines.geojson}"
CB=https://www2.census.gov/geo/tiger/GENZ2025/shp
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

curl -fsSLO "$CB/cb_2025_us_state_500k.zip"
# The lower 48 and DC: state FIPS below 60, less Alaska (02) and Hawaii (15).
# NAD83 to WGS84: the datums differ by about a metre here, far under the
# simplification, so GDAL's warning about which transform it picked is quiet.
ogr2ogr -f SQLite -dsco SPATIALITE=YES states.sqlite "/vsizip/cb_2025_us_state_500k.zip" \
  -nln states -nlt PROMOTE_TO_MULTI -t_srs EPSG:4326 -ct_opt WARN_ABOUT_DIFFERENT_COORD_OP=NO \
  -where "CAST(STATEFP AS INTEGER) < 60 AND STATEFP NOT IN ('02', '15')"
# The same states again, one row per polygon, so the outline can drop islets.
ogr2ogr -update -f SQLite states.sqlite "/vsizip/cb_2025_us_state_500k.zip" \
  -nln parts -explodecollections -nlt POLYGON -t_srs EPSG:4326 -ct_opt WARN_ABOUT_DIFFERENT_COORD_OP=NO \
  -where "CAST(STATEFP AS INTEGER) < 60 AND STATEFP NOT IN ('02', '15')"
n=$(ogrinfo -ro -q -sql "SELECT COUNT(*) AS n FROM states" states.sqlite | awk -F'= ' '/n \(Integer\)/{print $2}')
[ "$n" = "49" ] || { echo "expected 49 states and DC, got $n" >&2; exit 1; }
rm -f "$out"
ogr2ogr -f GeoJSON -lco COORDINATE_PRECISION=4 -lco RFC7946=YES -dialect sqlite -nln state_lines \
  -sql "SELECT a.STUSPS || '-' || b.STUSPS AS pair,
               ST_SimplifyPreserveTopology(ST_LineMerge(ST_Intersection(ST_Boundary(a.geometry), ST_Boundary(b.geometry))), 0.005) AS geometry
        FROM states a JOIN states b ON a.STUSPS < b.STUSPS AND ST_Touches(a.geometry, b.geometry)
        WHERE GeometryType(ST_Intersection(ST_Boundary(a.geometry), ST_Boundary(b.geometry))) LIKE '%LINESTRING%'
        UNION ALL
        SELECT 'outline' AS pair, ST_SimplifyPreserveTopology(ST_LineMerge(ST_Boundary(ST_Union(geometry))), 0.005) AS geometry
        FROM parts WHERE ST_Area(geometry, 1) >= 1e6" \
  "$out" states.sqlite
echo "$(basename "$out"): $(wc -c < "$out") bytes, $(grep -o '"pair"' "$out" | wc -l | tr -d ' ') features (state pairs and the outline)"
