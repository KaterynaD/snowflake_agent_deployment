{{ config(
    materialized='table',
    post_hook=[
        "DROP DATASET IF EXISTS {{ this }}",

        "CALL SYSTEM$CREATE_EVALUATION_DATASET(
            'Cortex Agent',
            '{{ this }}',
            '{{ this }}',
            OBJECT_CONSTRUCT(
                'query_text', 'INPUT_QUERY',
                'expected_tools', 'GROUND_TRUTH'
            )
        )"
    ]
) }}

SELECT
    QUESTION AS INPUT_QUERY,

    OBJECT_CONSTRUCT(
        'ground_truth_output',
        CONCAT(
            'Expected answer: ',
            EXPECTED_ANSWER_FILL_FROM_QUERY::VARCHAR,
            '. Evaluation criteria: ',
            EVALUATION_CRITERIA
        ),
        'ground_truth_invocations',
        ARRAY_CONSTRUCT(
            OBJECT_CONSTRUCT(
                'tool_name', EXPECTED_TOOL,
                'tool_input', QUESTION,
                'tool_output',
                CONCAT(
                    EXPECTED_ANSWER_FILL_FROM_QUERY::VARCHAR,
                    '. ',
                    EVALUATION_CRITERIA
                )
            )
        )
    )::VARIANT AS GROUND_TRUTH

FROM {{ ref('agent_eval_questions') }}