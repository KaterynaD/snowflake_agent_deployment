{{ config(materialized='snowflake_ddl') }}

CREATE CORTEX SEARCH SERVICE IF NOT EXISTS {{ this }}
    ON DISTRICT_NAME
    WAREHOUSE = {{ target.warehouse }}
    TARGET_LAG = '1 day'
AS
SELECT DISTINCT DISTRICT_NAME
FROM {{ source('common', 'dim_account') }}
WHERE DISTRICT_NAME IS NOT NULL
  AND TRIM(DISTRICT_NAME) <> '';