{% macro create_agent_eval_stage() %}

CREATE STAGE IF NOT EXISTS
    {{ this.database }}.{{ this.schema }}.AGENT_EVAL_CONFIG
    FILE_FORMAT = {{ this.database }}.{{ this.schema }}.AGENT_EVAL_YAML_FORMAT

{% endmacro %}