# Hadoop Metadata-Driven Orchestration

A metadata-driven ingestion framework for on-premise Hadoop (Cloudera/CDH style): **one row in a Hive
config table = one production job**. Shell scripts read the table and generate everything a job needs:
- Oozie workflow and coordinator XML for **Sqoop** imports, with bounded incremental watermarks.
- Agent configs for **Flume** spooling-directory ingestion.

Adding a source becomes an `INSERT`, not a code change, and deploying it takes minutes.

> **Reference implementation.** This is a from-scratch, open-source rebuild of an orchestration framework I built
> for a production Cloudera cluster. It contains no employer code, hosts or data. Every connection, path and job
> here is an example.

## How it works

```mermaid
flowchart LR
    CFG[(etl_meta.etl_job_config<br/>Hive ACID table)] -->|export_config.sh| PSV[jobs.psv]
    PSV -->|generate.sh<br/>validate + render| B[build/&lt;job&gt;/<br/>workflow.xml<br/>coordinator.xml<br/>job.properties]
    PSV --> FL[build/&lt;job&gt;/flume.conf]
    B -->|deploy.sh| HDFS[(HDFS /apps/etl)] --> OZ[Oozie coordinator<br/>cron schedule]
    OZ --> WF[get-watermark → sqoop-import → set-watermark]
    WF -->|UPDATE last_value| CFG
```

**Incremental loads are bounded and re-runnable.** Each run first reads the stored `last_value` and the
source's current high-water mark (`MAX(id)` for `APPEND`, "now" for `LASTMODIFIED`). It imports exactly
`(last_value, next_value]` into its own `batch=<nominal time>` directory, and only then advances the watermark. A
failed or repeated run re-imports the same window into the same directory, so nothing is skipped or duplicated.
Sqoop's built-in `--incremental` mode keeps that state outside the config table instead.

**Other details**
- Coordinators run with `concurrency=1`, so runs of the same job never overlap.
- Sqoop actions retry twice and then email the job owner.
- Credentials never appear in config or XML. `connections.conf` maps an alias to a JDBC URL and an HDFS `--password-file`.
- Every enabled row is validated before generation, and invalid rows are listed with all their problems. Examples: naming, absolute paths, `split_by` when `num_mappers > 1`, `check_column` for incremental modes, a known connection alias, a 5-field cron. The exit code is non-zero, so CI can gate on it.
- `deploy.sh` is idempotent. It replaces a running coordinator of the same name and supports `--dry-run`.
- The watermark scripts check their inputs before running any SQL (job names `[a-z0-9_]+`, numeric or timestamp watermarks).

## Config table

[`hive/etl_job_config.sql`](hive/etl_job_config.sql) defines it, and [`hive/seed_jobs.sql`](hive/seed_jobs.sql) adds five example
jobs: an Oracle `LASTMODIFIED` import, a MySQL `APPEND` import every 30 minutes, a weekly full refresh, a Flume
clickstream feed and a disabled job.

| Column | Purpose |
|---|---|
| `job_type` | `SQOOP_IMPORT` or `FLUME_SPOOL` |
| `conn_alias`, `source_table`, `split_by`, `num_mappers` | Sqoop source and parallelism |
| `incremental_mode`, `check_column`, `last_value` | `NONE`, `APPEND` or `LASTMODIFIED`, plus the watermark |
| `target_dir`, `file_format` | HDFS landing directory, and parquet, avro or text |
| `schedule_cron`, `queue`, `owner_email` | Oozie schedule, YARN queue, failure alerts |

## Usage

```bash
bin/export_config.sh            # Hive table -> config/jobs.psv  (needs beeline)
bin/generate.sh                 # validate + render into build/
bin/deploy.sh --dry-run         # show the hdfs/oozie commands
bin/deploy.sh --job sales_orders
```

The repo ships an example `config/jobs.psv`, so `bin/generate.sh` runs anywhere with bash 4+.

## Tests

```bash
bash tests/run_tests.sh
```

The suite has 29 checks:
- Generated output matches reviewed golden files, and all XML is well-formed.
- Each validation rule fires, and a malformed row is rejected.
- The deploy dry-run issues the right commands.
- The watermark scripts work against stubbed `beeline` and `sqoop`, including SQL-injection attempts.

CI also runs ShellCheck.

## Layout

```
bin/        export_config.sh, generate.sh, deploy.sh
lib/        common.sh (parsing, validation helpers, templating), get/set_watermark.sh (Oozie shell actions)
templates/  Oozie workflow/coordinator, job.properties, Flume agent
hive/       config table DDL + example rows
config/     env.conf, connections.conf, jobs.psv (example export)
tests/      run_tests.sh, fixtures, stubs, golden output
```

## License

MIT
