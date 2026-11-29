

{{ config(
    materialized='sql_runner',
    alias='AGENT_EVAL_RESULTS',
    pre_hook=[
        "{{ create_agent_eval_file_format() }}",
        "{{ create_agent_eval_stage() }}",        
        "{{ create_agent_eval_results_table() }}",
        "{{ create_agent_eval_procedure() }}"
    ]
) }}

-- depends_on: {{ ref('business_analytics_agent') }}
-- depends_on: {{ ref('agent_eval_data') }}

{% set eval_run_name = var(
    'agent_eval_run_name',
    'agent_eval_' ~ (invocation_id | replace('-', ''))
) %}

CALL {{ this.database }}.{{ this.schema }}.RUN_AGENT_EVALUATION(
    '{{ eval_run_name }}',
    {{ var('agent_eval_timeout_seconds', 1800) | int }}
)