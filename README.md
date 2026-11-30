# Snowflake AI Agent Deployment with dbt

**A dbt-native CI/CD framework for version-controlled Snowflake Cortex Agent deployments, with dependency-aware execution, pinned Skills, and automated evaluation gates.**

This repository extends the [Snowflake Semantic Agent](https://github.com/KaterynaD/snowflake-semantic-agent) project from a demonstrated analytics solution into a repeatable deployment workflow. Instead of deploying each Snowflake object through separate SQL scripts, the implementation brings the agent and its supporting objects into a single dbt project.

dbt manages model dependencies, execution order, testing, and documentation. GitHub Actions orchestrates release promotion between QA and Production. Snowflake provides the native AI services, agent versioning, Git integration, and evaluation infrastructure.

> This repository focuses on **deployment architecture and engineering**. For the dimensional model, semantic views, business definitions, agent design, Skills, MCP integration, and demonstrations, see the [companion project](https://github.com/KaterynaD/snowflake-semantic-agent).

## 1. Deployment architecture

The central idea is to represent Snowflake AI infrastructure as dbt models, even when the objects are not conventional tables or views.

| Component | Deployment mechanism |
| --- | --- |
| Conventional views and tables | Standard dbt materializations |
| Snowflake Semantic Views | `semantic_view` materialization from the Snowflake-Labs package |
| Cortex Search Services, Cortex Agent, MCP Server | Custom `snowflake_ddl` materialization |
| Stored procedures and supporting evaluation objects | dbt macros, hooks, and the custom `sql_runner` materialization |
| Evaluation questions and expected outcomes | Version-controlled dbt seed |
| Evaluation quality gate | dbt singular test |
| Agent Skills | Markdown files in the same Git repository, referenced by commit SHA |
| Release orchestration | GitHub Actions and a reusable Bash deployment script |

**dbt is the deployment engine, not just the transformation engine.** The project combines Snowflake-native DDL, procedural execution, standard dbt models, and AI evaluation within one dependency graph.

### dbt lineage and execution order

![dbt lineage graph showing Snowflake AI objects, evaluation workflow, and MCP server](assets/dbt-DAG.png)

*The actual lineage generated from this dbt project.*

The graph is built using dbt's `ref()` and `source()` functions. Explicit `-- depends_on:` declarations capture dependencies where a model executes procedural SQL rather than directly selecting from another relation.

This allows dbt to deploy upstream objects before the objects that depend on them. The evaluation results and the quality-gate test are part of the same graph. The MCP server depends on the agent and is also represented in the lineage.

Not every Snowflake object created by a hook is a separate dbt node; those objects inherit the execution order of their parent model. The graph represents deployment dependencies, rather than automatically discovering the internal lineage of every stored procedure or AI operation.

## 2. Git branches and environments

The repository uses three long-lived branches and three dbt targets. The intended schema mapping is shown below; actual connection settings come from the environment's untracked `profiles.yml`.

| Branch | dbt target | Example target schema | Purpose |
| --- | --- | --- | --- |
| `dev` | `dev` | `DW.SERVICE_DEV` | Development and local validation |
| `qa` | `qa` | `DW.SERVICE_QA` | Integration testing and AI quality evaluation |
| `main` | `prod` | `DW.SERVICE` | Last successfully promoted release |

The project assumes an existing dimensional data warehouse. Deployment targets isolate the objects being deployed; the current source definitions reference the same existing warehouse rather than creating separate copies of the source data.

### Release promotion

```mermaid
flowchart TD
    DEV["dev branch<br/>Develop and validate"] -->|"Merge and push"| QA["qa branch<br/>Candidate commit"]
    QA --> ACTION["GitHub Actions<br/>Checkout exact release SHA"]
    ACTION --> CHECK["Validate release ancestry<br/>and install dbt packages"]
    CHECK --> QAB["dbt build --target qa<br/>with pinned Skills commit"]
    QAB --> QAG{"QA build and<br/>evaluation passed?"}
    QAG -->|No| STOPQA["Stop<br/>No PROD deployment"]
    QAG -->|Yes| PRODB["dbt build --target prod<br/>with the same commit"]
    PRODB --> PRODG{"PROD build and<br/>evaluation passed?"}
    PRODG -->|No| STOPPROD["Stop<br/>main remains unchanged"]
    PRODG -->|Yes| MAIN["Fast-forward main<br/>to the released commit"]

    classDef release fill:#e0f2fe,stroke:#0284c7,color:#0c4a6e
    classDef gate fill:#fef3c7,stroke:#b45309,color:#78350f
    classDef success fill:#dcfce7,stroke:#15803d,color:#14532d
    classDef fail fill:#fee2e2,stroke:#dc2626,color:#7f1d1d
    class DEV,QA,ACTION,CHECK,QAB,PRODB release
    class QAG,PRODG gate
    class MAIN success
    class STOPQA,STOPPROD fail
```

The [GitHub Actions workflow](.github/workflows/deploy.yml) is triggered by a push to `qa`. It checks out the triggering commit, installs the pinned dbt versions, and calls [`ci/deploy.sh`](ci/deploy.sh). The workflow uses a concurrency group to avoid overlapping deployments.

The deployment script:

1. Resolves the checked-out Git commit as the release SHA.
2. Fetches `qa` and `main`, verifies that the release commit belongs to QA, and checks that `main` can be advanced without rewriting history. If that SHA is already on `main`, the script exits without redeploying.
3. Installs project packages using `dbt deps`.
4. Runs `dbt build --target qa`, including the evaluation quality gate.
5. If QA succeeds, rechecks the ancestry of `main` and runs `dbt build --target prod` with the **same release SHA**.
6. Only after a successful PROD build does it push that exact commit to `main`.

The script fails fast on errors. It does not cherry-pick or create a new production commit, and it does not force-push. The Git commit evaluated in QA is therefore the commit promoted to Production.

Promotion uses a full dbt build rather than state-based model selection. This is deliberate for this implementation: a change to a model, agent specification, Skill, macro, or evaluation dataset should be validated together with the rest of the release.

## 3. Custom dbt materializations

Standard dbt materializations are designed primarily to create or update data relations. This project also needs to execute arbitrary Snowflake SQL and deploy native AI objects that do not behave like ordinary tables or views.

Two custom materializations address different execution requirements.

| | `sql_runner` | `snowflake_ddl` |
| --- | --- | --- |
| Primary use | Procedural SQL that populates a persistent result table | DDL or a Snowflake Scripting statement that creates or modifies native objects |
| Execution | `run_query()` executes the compiled model SQL | `statement('main', auto_begin=False)` executes the compiled model SQL |
| Table creation | Delegated to a pre-hook or other SQL logic | Not managed by the materialization |
| Hooks | Pre- and post-hooks, with transaction-aware hook phases | Pre- and post-hooks |
| dbt return value | The target table relation | An empty relation list |
| Grants and documentation | Calls dbt grant and documentation helpers for the target relation | No relation-level grant or documentation management |
| Example in this project | Agent evaluation results | Cortex Search, Cortex Agent, MCP Server |

### `sql_runner`: procedural execution with a persistent result

Source: [macros/materializations/sql_runner.sql](macros/materializations/sql_runner.sql)

This materialization originated in my work on incorporating stored procedures into dbt projects. It makes a procedural operation a first-class dbt model without requiring the model SQL itself to be a `SELECT` statement.

At execution time the materialization:

1. Resolves the model's target table relation using its database, schema, and alias.
2. Runs pre-hooks, which may create prerequisite objects or ensure the output table exists.
3. Executes the compiled model SQL with `run_query()`  in this project, a stored procedure call.
4. Executes a lightweight `SELECT 1` in the dbt `main` statement block.
5. Runs post-hooks, calls dbt grant and documentation helpers, commits through the adapter, and returns the target relation to dbt.

The `SELECT 1` is an execution placeholder, not the model's data transformation. The actual work is performed by the compiled SQL in step 3.

For example, the [evaluation results model](models/evaluation/agent_eval_results.sql) uses this materialization. Its pre-hooks prepare the file format, stage, persistent results table, and evaluation stored procedure. The model then calls the procedure to execute the evaluation and append its results to the table.

A simplified excerpt illustrates the pattern:

```sql
{{ config(
    materialized='sql_runner',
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
```

The stored procedure can implement multi-step operations, asynchronous polling, error handling, and result persistence while dbt controls when it runs and which upstream objects must be available.

Resolving a relation in the materialization does not itself create the table. The table-creation pre-hook uses `CREATE TABLE IF NOT EXISTS`, preserving previously collected evaluation results. The stored procedure is recreated by its pre-hook, keeping its definition synchronized with the repository on each build.

In my earlier CI/CD implementation, a deployment flag distinguished DDL deployment from scheduled data processing. Here, the project itself is a deployment workflow, so the evaluation pre-hooks execute as part of each build.

### `snowflake_ddl`: first-class models for native Snowflake objects

Source: [macros/materializations/snowflake_ddl.sql](macros/materializations/snowflake_ddl.sql)

This is a deliberately small materialization for models that deploy Snowflake objects without producing a conventional dbt-managed data relation.

```jinja
{% materialization snowflake_ddl, default %}

    {{ run_hooks(pre_hooks) }}

    {% call statement('main', auto_begin=False) %}
        {{ model['compiled_code'] }}
    {% endcall %}

    {{ run_hooks(post_hooks) }}

    {{ return({'relations': []}) }}

{% endmaterialization %}
```

The compiled model SQL is the actual `main` statement. There is no dummy query, no generated `CREATE TABLE AS SELECT`, and no assumption that a table exists after execution.

The model owns the object's lifecycle. For example, it can use `CREATE ... IF NOT EXISTS`, an explicit `ALTER`, or a Snowflake Scripting block containing several operations executed as one statement.

Returning an empty relation list tells dbt that no traditional relation was materialized. The model still participates in dbt's DAG, dependency ordering, execution status, and lineage documentation through its model definition and references.

This distinction is important: the materialization executes the SQL written in each model; it is not a generic desired-state reconciler. Object-specific update and security behavior must be implemented explicitly.

### Background and design evolution

- [Stored Procedures in dbt: If You Really Want To Here's How](https://medium.com/@drogaieva/stored-procedures-in-dbt-if-you-really-want-to-heres-how-596bbc85a744)  the original `sql_runner` pattern and procedural models in dbt.
- [Stored Procedures in dbt: Putting Everything Together for CI/CD](https://medium.com/@drogaieva/stored-procedures-in-dbt-putting-everything-together-for-ci-cd-d8d6b69f5b4d)  extending the pattern with versioned DDL, macros, deployment hooks, and CI/CD.

The present project generalizes those ideas from warehouse transformations to AI infrastructure.

## 4. Version-controlled Skills and agent releases

Skills are now stored alongside the deployment code in [`skills/`](skills/). A Snowflake Git repository object provides access to those files from the agent specification.

On `dbt run` and `dbt build`, the project's [on-run-start macro](macros/other/fetch_agent_deployment_repo.sql) fetches the Git repository into Snowflake. The deployment script supplies the full 40-character release SHA as the `skills_commit` dbt variable.

Rather than pointing to a moving branch such as `branches/main`, the deployed specification uses commit-specific paths:

```text
@DW.SERVICE.AGENT_DEPLOYMENT_REPO/commits/<release-sha>/skills/<skill-name>
```

This means a subsequent change to a Skill on another branch does not silently change the content referenced by an earlier deployed agent version.

The [agent deployment model](models/agents/business_analytics_agent.sql) preserves existing agent versions:

```mermaid
flowchart TD
    GIT["Git release commit"] --> FETCH["Snowflake Git repository FETCH"]
    GIT --> VAR["skills_commit = release SHA"]
    FETCH --> PATH["Commit-pinned Skills paths"]
    VAR --> PATH
    PATH --> SPEC["Compile target-specific agent specification"]
    SPEC --> CREATE["CREATE AGENT IF NOT EXISTS"]
    CREATE --> LIVE["Ensure editable LIVE version exists"]
    LIVE --> ALTER["Update LIVE specification and metadata"]
    ALTER --> COMMIT["COMMIT agent version<br/>Comment records Git SHA"]
    COMMIT --> DEFAULT["SET DEFAULT_VERSION = LAST"]

    classDef git fill:#e0f2fe,stroke:#0284c7,color:#0c4a6e
    classDef version fill:#dcfce7,stroke:#15803d,color:#14532d
    class GIT,FETCH,VAR,PATH git
    class COMMIT,DEFAULT version
```

The agent is not dropped and recreated on every deployment. Instead, its editable LIVE specification is updated and committed as a named Snowflake agent version. The source Git SHA is recorded in the version comment for traceability.

QA and PROD have separate agent objects and version histories. Their Snowflake version numbers do not need to match: the Git SHA identifies the release shared by both environments. Environment-specific object names and warehouses are resolved during dbt compilation.

Pinned Skills preserve the historical Skill references; they do not freeze mutable downstream database objects or the data queried by historical agent versions.

## 5. Automated AI evaluation as a dbt quality gate

Unlike conventional data tests, an agent evaluation must assess not only whether a query executed successfully, but whether the agent chose the appropriate tools and returned a correct, logically consistent answer.

The evaluation workflow is implemented directly in dbt:

```mermaid
flowchart TD
    SEED["dbt seed<br/>Questions and expected outcomes"] --> DATA["Evaluation data model<br/>Register Snowflake dataset"]
    AGENT["Deployed, committed agent version"] --> RUN
    DATA --> RUN["sql_runner model<br/>Provision objects and call procedure"]
    RUN --> CONFIG["Generate per-run evaluation config<br/>with agent version"]
    CONFIG --> START["Start Snowflake AI evaluation"]
    START --> POLL["Poll until completion<br/>or fail on timeout / incomplete run"]
    POLL --> RESULTS["Append metrics to results table"]
    RESULTS --> TEST["dbt singular test<br/>Evaluate current invocation"]
    DATA --> TEST
    TEST --> GATE{"All quality checks pass?"}
    GATE -->|Yes| PASS["dbt build succeeds"]
    GATE -->|No| FAIL["dbt build fails<br/>Block release promotion"]

    classDef control fill:#e0f2fe,stroke:#0284c7,color:#0c4a6e
    classDef good fill:#dcfce7,stroke:#15803d,color:#14532d
    classDef bad fill:#fee2e2,stroke:#dc2626,color:#7f1d1d
    class SEED,DATA,AGENT,RUN,CONFIG,START,POLL,RESULTS,TEST control
    class PASS good
    class FAIL bad
```

The [seed file](seeds/agent_eval_questions.csv) versions the test questions, expected outcomes, expected tools, and evaluation criteria. The [evaluation data model](models/evaluation/agent_eval_data.sql) registers the Snowflake evaluation dataset.

The [evaluation procedure](macros/stored_procedures/create_agent_eval_procedure.sql) identifies the latest committed agent version, writes the evaluation configuration to a Snowflake stage, starts the evaluation, polls its status, and persists the completed results. The default timeout is 1,800 seconds (30 minutes).

The results model and the [quality-gate test](tests/assert_agent_eval_gate.sql) use the same evaluation run name, derived by default from the dbt invocation ID. This prevents results from a previous build from satisfying the current build's gate.

### Configurable evaluation thresholds

Thresholds are defined in [`dbt_project.yml`](dbt_project.yml).

| Evaluation metric | Minimum average score |
| --- | ---: |
| Answer correctness | 95% |
| Logical consistency | 90% |
| Tool selection accuracy | 90% |
| Tool execution accuracy | 95% |

For each required metric, the gate checks that the current completed run:

- has a distinct evaluated-input count and a score-row count that both match the expected question count;
- has no missing scores or reported metric errors;
- meets the configured minimum average score.

The test also fails for an empty evaluation dataset. Any failing check produces rows in the singular test, which has error severity and causes `dbt build` to fail.

The same gate runs in QA and Production. No separate Python evaluation or promotion application is required.

## 6. Repository structure

```text
snowflake_agent_deployment/
+-- .github/workflows/deploy.yml   # GitHub Actions entry point
+-- ci/deploy.sh                   # Release validation and promotion
+-- assets/dbt-DAG.png             # Generated dbt lineage
+-- dbt_project.yml                # Project configuration and thresholds
+-- requirements.txt               # Pinned Python dependencies
+-- packages.yml                   # Semantic View materialization package
+-- prerequisite-sql/              # Initial schema and Git integration setup
+-- macros/
¦   +-- materializations/          # sql_runner, snowflake_ddl, object DDL
¦   +-- other/                    # Fetch Snowflake Git repository
¦   +-- stored_procedures/        # Versioned procedure definitions
¦   +-- tables/                   # Persistent results table DDL
+-- models/
¦   +-- agents/
¦   +-- cortex_search/
¦   +-- evaluation/
¦   +-- mcp/
¦   +-- semantic_views/
¦   +-- views/
¦   +-- sources.yaml
+-- seeds/                         # Evaluation questions and criteria
+-- skills/                        # Commit-pinned agent knowledge
+-- tests/                         # Agent evaluation quality gate
```

## 7. Getting started

### Prerequisites

- An existing Snowflake warehouse with the data sources declared in `models/sources.yaml`. The companion repository documents the data and semantic architecture; source data is not distributed.
- Snowflake access to Cortex Agent, Semantic Views, Cortex Search, managed MCP, AI evaluations, and the required compute and privileges.
- Target schemas and a Snowflake Git repository object. Use the one-time setup scripts in [`prerequisite-sql/`](prerequisite-sql/), adapting object names and permissions to your environment. The Git repository must point to this deployment repository.
- Python 3.12 (as used by GitHub Actions), dbt Core 1.12.7, dbt-snowflake 1.12.5, and the Snowflake-Labs dbt Semantic View package 1.0.6.
- An existing dbt profile named `snowflake_agent_deployment` with `dev`, `qa`, and `prod` targets. dbt locates `profiles.yml` normally; credentials are excluded from Git.

### Local development

```bash
git clone https://github.com/KaterynaD/snowflake_agent_deployment.git
cd snowflake_agent_deployment
git switch dev

python -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
dbt deps
dbt debug --target dev
```

To validate a release candidate locally, first push its commit to the Git repository so Snowflake can fetch the referenced Skills. Then run:

```bash
SHA=$(git rev-parse HEAD)
VARS="{\"skills_commit\":\"$SHA\"}"

dbt build --target dev --vars "$VARS"
```

### Deploying a release

Merge an approved development commit into `qa` and push the QA branch to GitHub to trigger the release workflow.

The workflow supplies Snowflake credentials from GitHub Secrets:

- `SNOWFLAKE_ACCOUNT`
- `SNOWFLAKE_USER`
- `SNOWFLAKE_ROLE`
- `SNOWFLAKE_PRIVATE_KEY`
- `SNOWFLAKE_PRIVATE_KEY_PASSPHRASE` (as applicable)

Private key values are exposed to dbt by the workflow under the `DBT_ENV_SECRET_` environment-variable prefix.

**CI setup requirement:** The current workflow exports these environment variables but does not generate `profiles.yml`. Provision a profile on the runner before calling `ci/deploy.sh` (for example, by generating an environment-variable-based profile in an additional workflow setup step). A fresh GitHub-hosted runner does not inherit a local developer's profile. The workflow must also have permission to fast-forward `main`.

The same deployment script can be run manually from a clean working tree at the actual pushed QA release commit, using an appropriately configured dbt profile and Git credentials:

```bash
git switch qa
git pull --ff-only origin qa
bash ci/deploy.sh
```

**Note:** This is a full release command, not a QA-only command: a successful QA build will proceed to Production and then advance `main`. The workflow currently triggers on every push to `qa`, including documentation-only changes.

### Generate dbt documentation

After building the selected target, generate a standalone documentation site with the corresponding Skills commit:

```bash
SHA=$(git rev-parse HEAD)
dbt docs generate --static --target dev \
  --vars "{\"skills_commit\":\"$SHA\"}"
```

Open `target/static_index.html` in a browser to explore the project and its lineage.

## 8. Current scope and production considerations

This is a minimal, reproducible deployment design rather than a complete production release management platform. Its main guarantees are dependency-aware execution, QA-before-PROD validation, version-preserving agent deployment, immutable Skill references, and promotion of the tested Git commit.

The following considerations remain important for production hardening:

- **Activation and rollback:** The current agent model sets the new version as the default during each target build, before that target's evaluation runs. A QA failure prevents PROD deployment; a PROD failure prevents promotion of `main` but does not automatically revert changes already applied in Snowflake. A stronger release design would evaluate a candidate before activating it in Production and provide an explicit rollback procedure.
- **Object lifecycle:** The current Cortex Search and MCP models use `CREATE ... IF NOT EXISTS`. They bootstrap missing objects but do not reconcile specification changes on existing objects. Add explicit update logic where needed.
- **Isolation and privileges:** The deployment targets currently share existing warehouse sources. Extend isolation, role-based access, secret provisioning, and branch protection to suit the organization.
- **Evaluation governance:** Calibrate thresholds against repeated baseline evaluations, review expected outcomes as data evolves, and monitor AI cost, latency, and evaluation failures.

## 9. References

- [Snowflake Semantic Agent  architecture, business context, and demonstrations](https://github.com/KaterynaD/snowflake-semantic-agent)
- [Snowflake Cortex AI Cookbook  Agent CI/CD with dbt](https://docs.snowflake.com/en/developer-guide/cortex-ai-cookbook/agent-ci-cd-with-dbt)
- [Snowflake Cortex AI Cookbook  Agent versioning and promotion](https://docs.snowflake.com/en/developer-guide/cortex-ai-cookbook/agent-versioning-and-promotion)
- [Snowflake documentation  Cortex Agent evaluations](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-evaluations)
- [dbt documentation  Custom materializations](https://docs.getdbt.com/guides/create-new-materializations)

---

**Author:** [Kateryna Drogaieva](https://www.linkedin.com/in/kateryna-drogaieva/) · [Medium](https://medium.com/@drogaieva)
