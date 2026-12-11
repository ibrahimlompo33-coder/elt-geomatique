-- ELT Ouagadougou - LOAD brut (sources en ligne, pays entier, sans filtre).
-- Sources : HDX COD Burkina Faso (admin2/admin3) + HOTOSM OSM Burkina (roads/buildings).

CREATE SCHEMA IF NOT EXISTS raw;

CREATE OR REPLACE TABLE raw.bfa_admin2 AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{ADMIN2}}');

CREATE OR REPLACE TABLE raw.bfa_admin3 AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{ADMIN3}}');

CREATE OR REPLACE TABLE raw.bfa_roads AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{ROADS}}', layer='roads');

CREATE OR REPLACE TABLE raw.bfa_buildings AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{BUILDINGS}}', layer='buildings');
