{{ config(materialized='snowflake_ddl') }}

CREATE CORTEX SEARCH SERVICE IF NOT EXISTS {{ this }}
    ON NAME
    WAREHOUSE = {{ target.warehouse }}
    TARGET_LAG = '1 day'
AS
SELECT DISTINCT NAME
FROM {{ source('common', 'dim_account') }}
WHERE NAME IS NOT NULL
  AND TRIM(NAME) <> '';