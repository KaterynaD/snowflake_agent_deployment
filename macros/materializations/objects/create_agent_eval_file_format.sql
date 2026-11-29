{% macro create_agent_eval_file_format() %}

CREATE FILE FORMAT IF NOT EXISTS
    {{ this.database }}.{{ this.schema }}.AGENT_EVAL_YAML_FORMAT
    TYPE = CSV
    COMPRESSION = NONE
    FIELD_DELIMITER = NONE
    RECORD_DELIMITER = '\n'
    SKIP_HEADER = 0
    FIELD_OPTIONALLY_ENCLOSED_BY = NONE
    ESCAPE_UNENCLOSED_FIELD = NONE

{% endmacro %}