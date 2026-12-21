-- Single source of truth for every ingestion job. One row = one job.
-- Adding a job is an INSERT; no code change, no hand-written Oozie XML.
CREATE DATABASE IF NOT EXISTS etl_meta;

CREATE TABLE IF NOT EXISTS etl_meta.etl_job_config (
  job_name          STRING  COMMENT 'unique, [a-z0-9_]+; used for HDFS paths and Oozie app names',
  job_type          STRING  COMMENT 'SQOOP_IMPORT | FLUME_SPOOL',
  enabled           BOOLEAN,
  conn_alias        STRING  COMMENT 'SQOOP: key into conf/connections.conf (no credentials here)',
  source_table      STRING  COMMENT 'SQOOP: schema.table in the RDBMS',
  split_by          STRING  COMMENT 'SQOOP: column to split on; required when num_mappers > 1',
  num_mappers       INT,
  incremental_mode  STRING  COMMENT 'NONE | APPEND | LASTMODIFIED',
  check_column      STRING  COMMENT 'SQOOP incremental: monotonically increasing id or update timestamp',
  last_value        STRING  COMMENT 'incremental watermark, advanced by the workflow after each success',
  spool_dir         STRING  COMMENT 'FLUME: local directory the agent watches',
  target_db         STRING  COMMENT 'Hive database of the landing table',
  target_table      STRING,
  target_dir        STRING  COMMENT 'HDFS landing directory',
  file_format       STRING  COMMENT 'SQOOP: parquet | avro | text',
  schedule_cron     STRING  COMMENT 'SQOOP: Oozie coordinator cron, e.g. 0 2 * * *',
  queue             STRING  COMMENT 'YARN queue',
  owner_email       STRING  COMMENT 'failure notifications'
)
STORED AS ORC
TBLPROPERTIES ('transactional' = 'true');  -- ACID, so the workflow can UPDATE last_value
