{{ config(
    materialized='view',
    post_hook="{{ create_account_query(this) }}"
) }}

SELECT
    a.*,
    m.TOTAL_WON_OPPORTUNITIES,
    m.TOTAL_OPEN_OPPORTUNITIES,
    m.LATEST_START_DATE,
    m.LATEST_END_DATE,
    m.LATEST_OPEN_OPPORTUNITIES_MODIFIED_DATE,
    m.FIRST_INVOICED_DATE,
    m.TOTAL_WON_DEALS,
    m.TOTAL_WON_STATE_PROGRAM_DEALS,
    m.TOTAL_TRAINING_SESSIONS,
    m.LATEST_TRAINING_SESSION_ON,
    m.TOTAL_CASES,
    m.CURRENTLY_OPEN_CASES,
    m.LATEST_OPEN_CASE_MODIFIED_DATE,
    m.LATEST_CASE_CREATED_DATE,
    m.HAS_PRODUCT_LICENSES,
    m.HAS_PRODUCT_USAGE,
    m.LOADDATE AS METRICS_LOADED_AT
FROM {{ source('common', 'dim_account') }} a
JOIN {{ source('common', 'dim_account_metrics') }} m
    ON a.ACCOUNT_ID = m.ACCOUNT_ID