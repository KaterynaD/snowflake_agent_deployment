{% macro create_agent_eval_procedure() %}

{% set agent = ref('business_analytics_agent') %}
{% set eval_data = ref('agent_eval_data') %}

CREATE OR REPLACE PROCEDURE 
    {{ this.database }}.{{ this.schema }}.RUN_AGENT_EVALUATION(
        P_RUN_NAME VARCHAR,
        P_TIMEOUT_SECONDS INTEGER
    )
RETURNS VARIANT
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    V_AGENT_VERSION VARCHAR;
    V_QUERY_ID VARCHAR;
    V_CONFIG_PATH VARCHAR;
    V_CONFIG_JSON VARCHAR;
    V_COPY_SQL VARCHAR;
    V_RUN_STATUS VARCHAR DEFAULT 'CREATED';
    V_STARTED_AT TIMESTAMP_LTZ;
    V_PARTIAL_AT TIMESTAMP_LTZ;
    V_ROWS_SAVED INTEGER DEFAULT 0;

    E_INVALID_ARGS EXCEPTION (
        -20001, 'Invalid evaluation run name or timeout.'
    );

    E_NO_VERSION EXCEPTION (
        -20002, 'No committed agent version found.'
    );

    E_TIMEOUT EXCEPTION (
        -20003, 'Evaluation timed out.'
    );

    E_INCOMPLETE EXCEPTION (
        -20004, 'Evaluation did not complete. Check evaluation status.'
    );

BEGIN

    -- Validate input parameters.

    IF (
        P_RUN_NAME IS NULL
        OR NOT REGEXP_LIKE(
            P_RUN_NAME, '^[A-Za-z0-9_-]{1,128}$'
        )
        OR P_TIMEOUT_SECONDS IS NULL
        OR P_TIMEOUT_SECONDS <= 0
    ) THEN
        RAISE E_INVALID_ARGS;
    END IF;

    USE SCHEMA {{ this.database }}.{{ this.schema }};

    -- Identify the latest committed agent version.

    SHOW VERSIONS IN AGENT {{ agent }};

    V_QUERY_ID := SQLID;

    SELECT
        'VERSION$' ||
        MAX(TRY_TO_NUMBER(SPLIT_PART("name", '$', 2)))
    INTO :V_AGENT_VERSION
    FROM TABLE(RESULT_SCAN(:V_QUERY_ID));

    IF (V_AGENT_VERSION IS NULL) THEN
        RAISE E_NO_VERSION;
    END IF;

    -- Generate a separate configuration file for every run.

    V_CONFIG_PATH :=
        '@{{ this.database }}.{{ this.schema }}.AGENT_EVAL_CONFIG/'
        || P_RUN_NAME
        || '.yaml';

    SELECT TO_JSON(
        OBJECT_CONSTRUCT(
            'evaluation',
            OBJECT_CONSTRUCT(
                'agent_params',
                OBJECT_CONSTRUCT(
                    'agent_name', '{{ agent }}',
                    'agent_type', 'CORTEX AGENT',
                    'agent_version', :V_AGENT_VERSION
                ),
                'source_metadata',
                OBJECT_CONSTRUCT(
                    'type', 'dataset',
                    'dataset_name', '{{ eval_data }}'
                )
            ),
            'metrics',
            ARRAY_CONSTRUCT(
                OBJECT_CONSTRUCT(
                    'name', 'answer_correctness',
                    'version', 'v3'
                ),
                OBJECT_CONSTRUCT(
                    'name', 'logical_consistency',
                    'version', 'v3'
                ),
                OBJECT_CONSTRUCT(
                    'name', 'tool_selection_accuracy',
                    'version', 'v3'
                ),
                OBJECT_CONSTRUCT(
                    'name', 'tool_execution_accuracy',
                    'version', 'v3'
                )
            )
        )
    )
    INTO :V_CONFIG_JSON;

    -- Write the configuration file to the stage.

    V_COPY_SQL :=
        'COPY INTO ' || V_CONFIG_PATH
        || ' FROM (SELECT ?::VARCHAR)'
        || ' FILE_FORMAT = (FORMAT_NAME = '
        || '''{{ this.database }}.{{ this.schema }}.AGENT_EVAL_YAML_FORMAT'')'
        || ' SINGLE = TRUE'
        || ' OVERWRITE = TRUE'
        || ' HEADER = FALSE';

    EXECUTE IMMEDIATE :V_COPY_SQL
        USING (V_CONFIG_JSON);

    -- Start evaluation.

    CALL EXECUTE_AI_EVALUATION(
        'START',
        OBJECT_CONSTRUCT('run_name', :P_RUN_NAME),
        :V_CONFIG_PATH
    );

    V_STARTED_AT := CURRENT_TIMESTAMP();

    -- Wait for evaluation completion.

    LOOP

        CALL EXECUTE_AI_EVALUATION(
            'STATUS',
            OBJECT_CONSTRUCT('run_name', :P_RUN_NAME),
            :V_CONFIG_PATH
        );

        V_QUERY_ID := SQLID;

        SELECT UPPER("STATUS")
        INTO :V_RUN_STATUS
        FROM TABLE(RESULT_SCAN(:V_QUERY_ID));

        IF (V_RUN_STATUS = 'COMPLETED') THEN
            BREAK;
        END IF;

        IF (V_RUN_STATUS = 'CANCELLED') THEN
            RAISE E_INCOMPLETE;
        END IF;

        -- Allow transient PARTIALLY_COMPLETED status.

        IF (V_RUN_STATUS = 'PARTIALLY_COMPLETED') THEN

            IF (V_PARTIAL_AT IS NULL) THEN

                V_PARTIAL_AT := CURRENT_TIMESTAMP();

            ELSEIF (
                DATEDIFF(
                    'second',
                    V_PARTIAL_AT,
                    CURRENT_TIMESTAMP()
                ) >= 120
            ) THEN

                RAISE E_INCOMPLETE;

            END IF;

        ELSE

            V_PARTIAL_AT := NULL;

        END IF;

        -- Stop evaluation if the timeout is exceeded.

        IF (
            DATEDIFF(
                'second',
                V_STARTED_AT,
                CURRENT_TIMESTAMP()
            ) >= P_TIMEOUT_SECONDS
        ) THEN

            IF (V_RUN_STATUS <> 'PARTIALLY_COMPLETED') THEN

                CALL EXECUTE_AI_EVALUATION(
                    'CANCEL',
                    OBJECT_CONSTRUCT(
                        'run_name', :P_RUN_NAME
                    ),
                    :V_CONFIG_PATH
                );

            END IF;

            RAISE E_TIMEOUT;

        END IF;

        SELECT SYSTEM$WAIT(20);

    END LOOP;

    -- Append evaluation results to the permanent table.

    INSERT INTO {{ this }} (
        RUN_NAME,
        AGENT_VERSION,
        RUN_STATUS,
        EVALUATED_AT,
        RECORD_ID,
        INPUT_ID,
        REQUEST_ID,
        TIMESTAMP,
        DURATION_MS,
        INPUT,
        OUTPUT,
        ERROR,
        GROUND_TRUTH,
        METRIC_NAME,
        EVAL_AGG_SCORE,
        METRIC_TYPE,
        METRIC_STATUS,
        METRIC_CALLS,
        TOTAL_INPUT_TOKENS,
        TOTAL_OUTPUT_TOKENS,
        LLM_CALL_COUNT
    )
    SELECT
        :P_RUN_NAME,
        :V_AGENT_VERSION,
        :V_RUN_STATUS,
        CURRENT_TIMESTAMP(),
        R.RECORD_ID,
        R.INPUT_ID,
        R.REQUEST_ID,
        R.TIMESTAMP,
        R.DURATION_MS,
        R.INPUT,
        R.OUTPUT,
        R.ERROR,
        R.GROUND_TRUTH,
        R.METRIC_NAME,
        R.EVAL_AGG_SCORE,
        R.METRIC_TYPE,
        R.METRIC_STATUS,
        R.METRIC_CALLS,
        R.TOTAL_INPUT_TOKENS,
        R.TOTAL_OUTPUT_TOKENS,
        R.LLM_CALL_COUNT
    FROM TABLE(
        SNOWFLAKE.LOCAL.GET_AI_EVALUATION_DATA(
            '{{ agent.database | upper }}',
            '{{ agent.schema | upper }}',
            '{{ agent.identifier | upper }}',
            'CORTEX AGENT',
            :P_RUN_NAME
        )
    ) R
    WHERE NOT EXISTS (
        SELECT 1
        FROM {{ this }} H
        WHERE H.RUN_NAME = :P_RUN_NAME
    );

    V_ROWS_SAVED := SQLROWCOUNT;

    RETURN OBJECT_CONSTRUCT(
        'run_name', P_RUN_NAME,
        'agent_version', V_AGENT_VERSION,
        'status', V_RUN_STATUS,
        'rows_saved', V_ROWS_SAVED,
        'config_path', V_CONFIG_PATH
    );

END;
$$

{% endmacro %}