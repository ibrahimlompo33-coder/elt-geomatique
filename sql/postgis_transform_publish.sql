-- ELT Geomatique - Variante PostGIS (meme logique que DuckDB, dialecte PostgreSQL/PostGIS).
-- Cible : PostgreSQL avec extension PostGIS (votre serveur local sur 5432).
-- Prerequis : auth via ~/.pgpass ou PGPASSWORD, puis :
--   createdb elt_geomatique
--   psql -d elt_geomatique -c "CREATE EXTENSION postgis; CREATE SCHEMA raw; CREATE SCHEMA staging; CREATE SCHEMA marts;"
-- Chargement brut (EXTRACT+LOAD) avec ogr2ogr, couche par couche, par ex :
--   ogr2ogr -f PostgreSQL PG:"host=localhost dbname=elt_geomatique user=postgres" ^
--     "limites_administratives.gpkg" -lco SCHEMA=raw -lco GEOMETRY_NAME=geom -nln limites_administratives
-- (repeter pour communes_dakar, routes_dakar, hotels_dakar)
-- Puis : psql -d elt_geomatique -f sql/postgis_transform_publish.sql

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS marts;

CREATE OR REPLACE TABLE staging.admin_boundaries AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       NULLIF(TRIM(admin_level), '') AS admin_level,
       ST_CollectionExtract(ST_MakeValid(geom), 3) AS geom_wgs84
FROM raw.limites_administratives WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.communes AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       ST_CollectionExtract(ST_MakeValid(geom), 3) AS geom_wgs84
FROM raw.communes_dakar WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.roads AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       COALESCE(NULLIF(TRIM(highway), ''), 'unknown') AS road_class,
       NULLIF(TRIM(ref), '') AS ref,
       ST_CollectionExtract(ST_MakeValid(geom), 2) AS geom_wgs84,
       ST_Length(geom::geography) AS length_m
FROM raw.routes_dakar WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.hotels AS
SELECT ogr_fid,
       NULLIF(TRIM(DESCRIPTIF), '') AS nom,
       NULLIF(TRIM(REG), '') AS region,
       NULLIF(TRIM(DEPT), '') AS departement,
       NULLIF(TRIM(CAV), '') AS cav,
       TRY_CAST(LONGITUDE AS DOUBLE PRECISION) AS lon_declared,
       TRY_CAST(LATITUDE AS DOUBLE PRECISION) AS lat_declared,
       geom AS geom_wgs84,
       ST_IsValid(geom) AS geom_is_valid
FROM raw.hotels_dakar WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.hotels_enrichis AS
SELECT h.*, c.name AS commune_nom, c.osm_id AS commune_osm_id
FROM staging.hotels h
LEFT JOIN LATERAL (
    SELECT name, osm_id FROM staging.communes c
    WHERE ST_Within(h.geom_wgs84, c.geom_wgs84) LIMIT 1
) c ON true;

CREATE OR REPLACE TABLE marts.mart_limites_administratives AS
SELECT * FROM staging.admin_boundaries ORDER BY admin_level, name;

CREATE OR REPLACE TABLE marts.mart_routes_longueur_par_classe AS
SELECT road_class, COUNT(*) AS nb_segments,
       ROUND((SUM(length_m) / 1000.0)::numeric, 2) AS longueur_km
FROM staging.roads GROUP BY road_class ORDER BY longueur_km DESC;

CREATE OR REPLACE TABLE marts.mart_hotels_par_commune AS
SELECT COALESCE(commune_nom, 'hors commune') AS commune, COUNT(*) AS nb_hotels
FROM staging.hotels_enrichis
GROUP BY COALESCE(commune_nom, 'hors commune') ORDER BY nb_hotels DESC;

CREATE OR REPLACE TABLE marts.mart_hotels_spatiaux AS
SELECT nom, region, departement, commune_nom, lon_declared, lat_declared,
       geom_wgs84 AS geom
FROM staging.hotels_enrichis;

CREATE INDEX IF NOT EXISTS idx_admin_geom ON staging.admin_boundaries USING GIST (geom_wgs84);
CREATE INDEX IF NOT EXISTS idx_communes_geom ON staging.communes USING GIST (geom_wgs84);
CREATE INDEX IF NOT EXISTS idx_roads_geom ON staging.roads USING GIST (geom_wgs84);
CREATE INDEX IF NOT EXISTS idx_hotels_geom ON staging.hotels_enrichis USING GIST (geom_wgs84);
