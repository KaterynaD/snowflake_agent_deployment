{{ config(materialized='snowflake_ddl') }}

CREATE CORTEX SEARCH SERVICE IF NOT EXISTS {{ this }}
    ON CUSTOMER_NAME
    WAREHOUSE = {{ target.warehouse }}
    TARGET_LAG = '1 day'
AS
SELECT DISTINCT CUSTOMER_NAME
FROM {{ source('common', 'dim_account') }}
WHERE CUSTOMER_NAME IS NOT NULL
  AND TRIM(CUSTOMER_NAME) <> '';