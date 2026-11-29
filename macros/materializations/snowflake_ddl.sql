{% materialization snowflake_ddl, default %}

    {{ run_hooks(pre_hooks) }}

    {% call statement('main', auto_begin=False) %}
        {{ model['compiled_code'] }}
    {% endcall %}

    {{ run_hooks(post_hooks) }}

    {{ return({'relations': []}) }}

{% endmaterialization %}