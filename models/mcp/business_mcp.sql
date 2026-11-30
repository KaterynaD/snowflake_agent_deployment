{{ config(
    materialized='snowflake_ddl',
    alias='BUSINESS_MCP'
) }}

{% set agent = ref('business_analytics_agent') %}

CREATE MCP SERVER IF NOT EXISTS {{ this }}
FROM SPECIFICATION $$
tools:
  - name: "business_agent"
    type: "CORTEX_AGENT_RUN"
    identifier: "{{ agent.database }}.{{ agent.schema }}.{{ agent.identifier }}"
    title: "Business Analytics Agent"
    description: "Answers business questions about ARR, bookings, product usage and customer accounts."
$$;