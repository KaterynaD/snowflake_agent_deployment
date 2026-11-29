{{ config(severity='error') }}

{% set thresholds = var('agent_eval_thresholds') %}

{% set eval_run_name = var(
    'agent_eval_run_name',
    'agent_eval_' ~ (invocation_id | replace('-', ''))
) %}

WITH THRESHOLDS AS (

    SELECT
        COLUMN1 AS METRIC_NAME,
        COLUMN2 AS MIN_REQUIRED_SCORE
    FROM VALUES
        (
            'answer_correctness',
            {{ thresholds['answer_correctness'] }}
        ),
        (
            'logical_consistency',
            {{ thresholds['logical_consistency'] }}
        ),
        (
            'tool_selection_accuracy',
            {{ thresholds['tool_selection_accuracy'] }}
        ),
        (
            'tool_execution_accuracy',
            {{ thresholds['tool_execution_accuracy'] }}
        )

),

EXPECTED AS (

    SELECT COUNT(*) AS EXPECTED_QUESTIONS
    FROM {{ ref('agent_eval_data') }}

),

SCORES AS (

    SELECT
        LOWER(METRIC_NAME) AS METRIC_NAME,

        COUNT(*) AS SCORE_ROWS,

        COUNT(DISTINCT INPUT_ID)
            AS QUESTIONS_EVALUATED,

        AVG(COALESCE(EVAL_AGG_SCORE, 0))
            AS AVG_SCORE,

        SUM(
            IFF(EVAL_AGG_SCORE IS NULL, 1, 0)
        ) AS MISSING_SCORES,

        SUM(
            IFF(
                NULLIF(ERROR, '') IS NOT NULL
                OR COALESCE(
                    TRY_TO_NUMBER(
                        METRIC_STATUS:status::VARCHAR
                    ),
                    0
                ) >= 400,
                1,
                0
            )
        ) AS ERRORS

    FROM {{ ref('agent_eval_results') }}

    WHERE RUN_NAME = '{{ eval_run_name }}'
      AND RUN_STATUS = 'COMPLETED'

    GROUP BY 1

),

GATE AS (

    SELECT
        T.METRIC_NAME,
        T.MIN_REQUIRED_SCORE,
        E.EXPECTED_QUESTIONS,

        COALESCE(S.QUESTIONS_EVALUATED, 0)
            AS QUESTIONS_EVALUATED,

        COALESCE(S.SCORE_ROWS, 0)
            AS SCORE_ROWS,

        COALESCE(S.AVG_SCORE, 0)
            AS AVG_SCORE,

        COALESCE(S.MISSING_SCORES, 0)
            AS MISSING_SCORES,

        COALESCE(S.ERRORS, 0)
            AS ERRORS

    FROM THRESHOLDS T

    CROSS JOIN EXPECTED E

    LEFT JOIN SCORES S
        ON T.METRIC_NAME = S.METRIC_NAME

)

SELECT *
FROM GATE

WHERE EXPECTED_QUESTIONS = 0
   OR QUESTIONS_EVALUATED <> EXPECTED_QUESTIONS
   OR SCORE_ROWS <> EXPECTED_QUESTIONS
   OR AVG_SCORE < MIN_REQUIRED_SCORE
   OR MISSING_SCORES > 0
   OR ERRORS > 0