-- ELT Ouagadougou - TRANSFORM + PUBLISH.
-- Perimetre Ouagadougou (grand Ouaga) : lon -1.72..-1.28, lat 12.22..12.52 (EPSG:4326).

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS marts;

-- ---------- STAGING filtre Ouaga : admin ----------
CREATE OR REPLACE TABLE staging.admin2_ouaga AS
SELECT adm2_pcode, NULLIF(TRIM(adm2_name), '') AS name,
       NULLIF(TRIM(adm1_name), '') AS region,
       ST_Area(ST_Transform(geom, 'EPSG:4326', 'EPSG:3857')) / 1000000.0 AS area_km2,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       _batch_id
FROM raw.bfa_admin2
WHERE geom IS NOT NULL
  AND ST_Intersects(geom, ST_MakeEnvelope(-1.72, 12.22, -1.28, 12.52));

CREATE OR REPLACE TABLE staging.admin3_ouaga AS
SELECT adm3_pcode, NULLIF(TRIM(adm3_name), '') AS name,
       NULLIF(TRIM(adm2_name), '') AS province,
       NULLIF(TRIM(adm1_name), '') AS region,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       _batch_id
FROM raw.bfa_admin3
WHERE geom IS NOT NULL
  AND ST_Intersects(geom, ST_MakeEnvelope(-1.72, 12.22, -1.28, 12.52));

-- ---------- STAGING filtre Ouaga : routes ----------
CREATE OR REPLACE TABLE staging.roads_ouaga AS
SELECT id,
       NULLIF(TRIM(name), '') AS name,
       COALESCE(NULLIF(TRIM(highway), ''), 'unknown') AS road_class,
       NULLIF(TRIM(surface), '') AS surface,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       ST_Length(ST_Transform(geom, 'EPSG:4326', 'EPSG:3857')) AS length_m,
       _batch_id
FROM raw.bfa_roads
WHERE geom IS NOT NULL
  AND ST_Intersects(geom, ST_MakeEnvelope(-1.72, 12.22, -1.28, 12.52));

-- ---------- STAGING filtre Ouaga : batiments ----------
CREATE OR REPLACE TABLE staging.buildings_ouaga AS
SELECT id,
       NULLIF(TRIM(name), '') AS name,
       NULLIF(TRIM(building), '') AS building_type,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       ST_Area(ST_Transform(CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END, 'EPSG:4326', 'EPSG:3857')) AS area_m2,
       _batch_id
FROM raw.bfa_buildings
WHERE geom IS NOT NULL
  AND ST_Intersects(geom, ST_MakeEnvelope(-1.72, 12.22, -1.28, 12.52));

-- ---------- ENRICHISSEMENT SPATIAL : batiment -> commune (admin3) ----------
CREATE OR REPLACE TABLE staging.buildings_enrichis AS
SELECT b.*, c.name AS commune_nom, c.adm3_pcode AS commune_pcode
FROM staging.buildings_ouaga b
LEFT JOIN LATERAL (
    SELECT name, adm3_pcode FROM staging.admin3_ouaga c
    WHERE ST_Within(ST_Centroid(b.geom_wgs84), c.geom_wgs84)
    LIMIT 1
) c ON true;

-- ---------- MARTS PUBLIES ----------
CREATE OR REPLACE TABLE marts.mart_admin2_ouaga AS
SELECT * FROM staging.admin2_ouaga ORDER BY name;

CREATE OR REPLACE TABLE marts.mart_admin3_ouaga AS
SELECT * FROM staging.admin3_ouaga ORDER BY province, name;

CREATE OR REPLACE TABLE marts.mart_routes_longueur_par_classe_ouaga AS
SELECT road_class,
       COUNT(*) AS nb_segments,
       ROUND(SUM(length_m) / 1000.0, 2) AS longueur_km
FROM staging.roads_ouaga
GROUP BY road_class
ORDER BY longueur_km DESC;

CREATE OR REPLACE TABLE marts.mart_batiments_par_commune AS
SELECT COALESCE(commune_nom, 'hors commune') AS commune,
       COUNT(*) AS nb_batiments,
       ROUND(SUM(area_m2) / 10000.0, 2) AS surface_totale_ha
FROM staging.buildings_enrichis
GROUP BY COALESCE(commune_nom, 'hors commune')
ORDER BY nb_batiments DESC;

CREATE OR REPLACE TABLE marts.mart_batiments_ouaga AS
SELECT id, name, building_type, commune_nom, area_m2, geom_wgs84 AS geom
FROM staging.buildings_enrichis;

-- ---------- CONTROLE QUALITE ----------
CREATE OR REPLACE TABLE marts.dq_report AS
SELECT 'admin2_ouaga' AS source, COUNT(*) AS total,
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END) AS null_geom,
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END) AS invalid_geom,
       'geometries invalides restantes' AS note
FROM staging.admin2_ouaga
UNION ALL
SELECT 'admin3_ouaga', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END),
       'geometries invalides restantes'
FROM staging.admin3_ouaga
UNION ALL
SELECT 'roads_ouaga', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END),
       'geometries invalides restantes'
FROM staging.roads_ouaga
UNION ALL
SELECT 'buildings_sans_commune', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN commune_nom IS NULL THEN 1 ELSE 0 END),
       'batiments hors des communes admin3 du perimetre'
FROM staging.buildings_enrichis;
