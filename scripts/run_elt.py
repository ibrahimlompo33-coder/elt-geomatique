"""Pipeline ELT geomatique : Extract (GDAL) -> Load brut -> Transform SQL -> Publish.

Entrepot local DuckDB Spatial. Deux presets :
  dakar : sources GPKG locales (qgis_stage/gpkg_par_couche)
  ouaga : sources en ligne telechargees dans data/ouaga_raw
          (HDX limites admin Burkina + HOTOSM routes/batiments OSM)

Usage :
  python scripts/run_elt.py                # preset dakar (defaut)
  python scripts/run_elt.py --preset ouaga # preset Ouagadougou (en ligne)
"""
import argparse
import json
import shutil
import subprocess
import time
from datetime import datetime
from pathlib import Path

import duckdb

PRESETS = {
    "dakar": {
        "load_sql": "01_load_raw.sql",
        "transform_sql": "02_transform_publish.sql",
        "raw_tables": ["limites_administratives", "communes_dakar", "routes_dakar", "hotels_dakar"],
        "mart_tables": ["mart_limites_administratives", "mart_routes_longueur_par_classe",
                        "mart_hotels_par_commune", "mart_hotels_spatiaux", "dq_report"],
        "index_tables": ["staging.admin_boundaries", "staging.communes",
                         "staging.roads", "staging.hotels_enrichis"],
        "exports": {
            "marts.mart_hotels_spatiaux": (
                "nom,region,departement,commune_nom,lon_declared,lat_declared,coord_ecart_m,geom_wgs84 AS geom",
                "hotels_par_commune"),
            "staging.roads": ("osm_id,name,road_class,ref,length_m,geom_wgs84 AS geom", "routes_dakar"),
            "staging.admin_boundaries": ("osm_id,name,admin_level,geom_wgs84 AS geom", "limites_administratives"),
        },
    },
    "ouaga": {
        "load_sql": "01_load_raw_ouaga.sql",
        "transform_sql": "02_transform_publish_ouaga.sql",
        "raw_tables": ["bfa_admin2", "bfa_admin3", "bfa_roads", "bfa_buildings"],
        "mart_tables": ["mart_admin2_ouaga", "mart_admin3_ouaga",
                        "mart_routes_longueur_par_classe_ouaga",
                        "mart_batiments_par_commune", "mart_batiments_ouaga", "dq_report"],
        "index_tables": ["staging.admin2_ouaga", "staging.admin3_ouaga",
                         "staging.roads_ouaga", "staging.buildings_enrichis"],
        "exports": {
            "marts.mart_batiments_ouaga": ("id,name,building_type,commune_nom,area_m2,geom", "batiments_ouaga"),
            "staging.roads_ouaga": ("id,name,road_class,surface,length_m,geom_wgs84 AS geom", "routes_ouaga"),
            "staging.admin3_ouaga": ("adm3_pcode,name,province,region,geom_wgs84 AS geom", "communes_ouaga"),
        },
    },
}


def run_sql_file(con, path, replacements):
    sql = Path(path).read_text(encoding="utf-8")
    for k, v in replacements.items():
        sql = sql.replace(k, v)
    statements = [s.strip() for s in sql.split(";\n") if s.strip()]
    for stmt in statements:
        con.execute(stmt)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parent.parent
    ap.add_argument("--preset", choices=sorted(PRESETS), default="dakar")
    ap.add_argument("--source-dir", default=None,
                    help="defaut: ../qgis_stage/gpkg_par_couche (dakar) ou data/ouaga_raw (ouaga)")
    ap.add_argument("--db", default=None)
    ap.add_argument("--batch-id", default=None)
    args = ap.parse_args()

    cfg = PRESETS[args.preset]
    batch = args.batch_id or datetime.now().strftime("elt_%Y%m%d_%H%M%S")
    if args.source_dir:
        src = Path(args.source_dir)
    elif args.preset == "ouaga":
        src = root / "data" / "ouaga_raw"
    else:
        src = root.parent / "qgis_stage" / "gpkg_par_couche"
    if args.preset == "ouaga":
        repl = {
            "{{BATCH_ID}}": batch,
            "{{ADMIN2}}": (src / "admin" / "bfa_admin2.geojson").as_posix(),
            "{{ADMIN3}}": (src / "admin" / "bfa_admin3.geojson").as_posix(),
            "{{ROADS}}": (src / "roads" / "roads.gpkg").as_posix(),
            "{{BUILDINGS}}": (src / "buildings" / "buildings.gpkg").as_posix(),
        }
    else:
        repl = {
            "{{BATCH_ID}}": batch,
            "{{LIMITES}}": (src / "limites_administratives.gpkg").as_posix(),
            "{{COMMUNES}}": (src / "communes_dakar.gpkg").as_posix(),
            "{{ROUTES}}": (src / "routes_dakar.gpkg").as_posix(),
            "{{HOTELS}}": (src / "hotels_dakar.gpkg").as_posix(),
        }
    db = args.db or str(root / ("elt_ouaga.duckdb" if args.preset == "ouaga" else "elt.duckdb"))
    print(f"=== ELT preset={args.preset} batch {batch} | sources: {src} ===")
    t0 = time.time()

    con = duckdb.connect(db)
    con.execute("INSTALL spatial; LOAD spatial;")
    con.execute("SET geometry_always_xy = true;")
    con.execute("CREATE TABLE IF NOT EXISTS elt_log (batch_id VARCHAR, step VARCHAR, "
                "table_name VARCHAR, row_count BIGINT, executed_at TIMESTAMP)")

    run_sql_file(con, root / "sql" / cfg["load_sql"], repl)
    raw_counts = {}
    for t in cfg["raw_tables"]:
        n = con.execute(f"SELECT COUNT(*) FROM raw.{t}").fetchone()[0]
        raw_counts[t] = int(n)
        con.execute("INSERT INTO elt_log VALUES (?,?,?,?,now())", [batch, "LOAD", f"raw.{t}", int(n)])
        print(f"[LOAD] raw.{t}: {n} lignes")

    run_sql_file(con, root / "sql" / cfg["transform_sql"], {})
    mart_counts = {}
    for t in cfg["mart_tables"]:
        n = con.execute(f"SELECT COUNT(*) FROM marts.{t}").fetchone()[0]
        mart_counts[t] = int(n)
        con.execute("INSERT INTO elt_log VALUES (?,?,?,?,now())", [batch, "PUBLISH", f"marts.{t}", int(n)])
        print(f"[PUBLISH] marts.{t}: {n} lignes")

    for tbl in cfg["index_tables"]:
        try:
            con.execute(f"CREATE INDEX IF NOT EXISTS idx_{tbl.replace('.', '_')} "
                        f"ON {tbl} USING RTREE(geom_wgs84)")
        except Exception as e:
            print(f"[WARN] index RTREE {tbl} ignore: {e}")

    dq = con.execute("SELECT * FROM marts.dq_report").fetchall()
    print("--- dq_report ---")
    for row in dq:
        print(" ", row)

    out_dir = root / "outputs"
    out_dir.mkdir(exist_ok=True)
    exported = {}
    for table, (cols, layer) in cfg["exports"].items():
        target = out_dir / f"{layer}.gpkg"
        try:
            con.execute(f"COPY (SELECT {cols} FROM {table}) TO '{target.as_posix()}' "
                        f"(FORMAT GDAL, LAYER '{layer}', DRIVER 'GPKG')")
            exported[layer] = str(target)
        except Exception as e:
            geojson = target.with_suffix(".geojson")
            try:
                con.execute(f"COPY (SELECT {cols} FROM {table}) TO '{geojson.as_posix()}' (FORMAT GDAL, DRIVER 'GeoJSON')")
                exported[layer] = str(geojson)
                if shutil.which("ogr2ogr"):
                    subprocess.run(["ogr2ogr", "-overwrite", "-f", "GPKG", str(target),
                                    str(geojson), "-nln", layer], check=True,
                                   capture_output=True, text=True)
                    exported[layer] = str(target)
            except Exception as e2:
                print(f"[WARN] export {layer} echoue: {e} / {e2}")
        if layer in exported:
            print(f"[EXPORT] {exported[layer]}")

    summary = {
        "preset": args.preset,
        "batch_id": batch,
        "db": db,
        "raw_counts": raw_counts,
        "mart_counts": mart_counts,
        "dq_report": [list(r) for r in dq],
        "exports": exported,
        "elapsed_s": round(time.time() - t0, 1),
    }
    (out_dir / f"elt_run_summary_{args.preset}.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False))
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    con.close()


if __name__ == "__main__":
    main()
