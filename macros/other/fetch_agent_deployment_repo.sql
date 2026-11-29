{% macro fetch_agent_deployment_repo() %}

    {% if flags.WHICH in ['run', 'build'] %}

        ALTER GIT REPOSITORY DW.SERVICE.AGENT_DEPLOYMENT_REPO FETCH

    {% else %}

        SELECT 1

    {% endif %}

{% endmacro %}