# Enterprise Knowledge Platform

Search a collection of documents by meaning and trace each match back to its source page. The sample query, **“How do I secure access to S3?”**, runs against an [AWS security guide](data/sample_docs/aws-caf-security-perspective.pdf) included in the repository.

[Run locally](#local-demo) · [Explore the pipeline](#architecture) · [Check data quality](#data-quality) · [Set up the cloud workflow](#cloud-workflow)

## Architecture

The local demo ranks passages in memory and can send them to Ollama for answer generation. The cloud workflow separates document processing in **Databricks** from vector search in **Snowflake**. A Parquet export lets you inspect and validate the data between the two systems.

```mermaid
flowchart TD
    D["Source documents"] --> L["Local Python pipeline"]
    D --> S["Databricks / PySpark"]
    L --> R["Rank passages by cosine similarity"]
    R --> P["Source pages and scores"]
    R -->|Optional| O["Local answer with Ollama"]
    S --> T["Parse pages and split text"]
    T --> E["Generate embeddings"]
    E --> F["Parquet export"]
    F --> V["Local validation and load"]
    V --> W["Snowflake staging table"]
    W --> X["Vector search in Snowflake"]
```

| Stage | Implementation | What to look for |
| --- | --- | --- |
| Parse and split | [Parser](src/ekp/parsing/parsers.py) and [chunker](src/ekp/processing/chunking.py) | Document names, page numbers and deterministic chunk IDs |
| Embed | [Sentence Transformers](src/ekp/embeddings/embedder.py) | Normalized embeddings with `BAAI/bge-small-en-v1.5` by default |
| Validate and load | [Transfer script](scripts/transfer-databricks-to-snowflake.py) and [Snowflake writes](src/ekp/storage/snowflake.py) | Checks before staging and conversion to `VECTOR(FLOAT, 384)` |
| Retrieve | [Python retrieval](src/ekp/local/pipeline.py) and [Snowflake SQL](sql/snowflake/004_semantic_search_example.sql) | Cosine similarity and ranked passages |

## Local demo

Use Python 3.12 and PowerShell from the repository root. The first run downloads the embedding model unless it is already cached. You can run retrieval without cloud accounts or an LLM.

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe .\scripts\run-local.py "How do I secure access to S3?" --top-k 3
```

The CLI prints up to three matches with the document name, page number, similarity score and a text preview. Pass `--docs` to search another directory. To generate an answer as well, start Ollama with the configured model available (default `llama3.1`) and add `--ollama`.

## Data quality

Run the [test suite](tests) locally. The live integration test is opt-in.

```powershell
.\.venv\Scripts\python.exe -m pytest tests -q
```

- **Before loading**, the transfer script checks required columns, rejects empty exports and verifies that every embedding has 384 values. Use `--expected-document` to require a specific source file.
- **After loading**, the [integration test](tests/test_cloud_integration.py) reconciles the sample PDF's chunk count between Parquet and Snowflake. It also checks embedding dimensions in the export and verifies that the minimum vector self-distance in Snowflake is approximately zero.

The count check covers the sample document. It does not compare the contents of every row or measure retrieval quality.

## Cloud workflow

Use an isolated development environment. The transfer below **replaces the contents of both target tables by default**. Cloud services may incur charges.

### 1. Prepare Snowflake

The [Snowflake Terraform module](terraform/snowflake) defines the database, schema, tables, warehouse, resource monitor and access role. Its defaults include a 60-second auto-suspend interval and a one-credit monthly warehouse quota with a suspension trigger at 90%.

Use Terraform 1.6 or later. Supply the organization, account, user, password and role through the [module inputs](terraform/snowflake/variables.tf) using your environment's secret management. Review the plan before applying it.

```powershell
terraform -chdir=terraform/snowflake init
terraform -chdir=terraform/snowflake validate
terraform -chdir=terraform/snowflake plan -out snowflake.tfplan
terraform -chdir=terraform/snowflake apply snowflake.tfplan
```

For the Python loader, configure the connection using [the example environment file](.env.example) and [application settings](src/ekp/config.py). Keep credentials and Terraform state private. Use an account with the appropriate role and grants.

### 2. Run the document jobs in Databricks

Make the repository's `src` directory and Python dependencies available to the Spark runtime. Use a separate input and output directory for each job. Each stage accepts `--input-path` and `--output-path` and defaults to overwriting its output.

| Order | Job | Input | Output |
| --- | --- | --- | --- |
| 1 | [Parse documents](jobs/databricks/01_parse_documents.py) | Source files | Pages in Parquet |
| 2 | [Split pages](jobs/databricks/02_chunk_documents.py) | Pages | Overlapping text chunks in Parquet |
| 3 | [Generate embeddings](jobs/databricks/03_generate_embeddings.py) | Chunks | Chunks with embeddings in Parquet |

The [Terraform module](terraform/databricks) creates a managed volume, uploads the sample PDF and Python sources, and defines a serverless job with three tasks. Use an existing Unity Catalog catalog and schema where you can create volumes. The job needs access to its Python dependencies and embedding model. Override `TF_VAR_embedding_model` with an accessible model path if needed. Use a model with 384 output dimensions.

Authenticate using the Databricks CLI, then review the plan before applying. Use a dedicated test workspace and fresh paths. Check the [input defaults](terraform/databricks/variables.tf) for your workspace. If you have existing state, review any replacements carefully. The old cluster and fourth task are no longer part of this module.

```powershell
$env:TF_VAR_databricks_host = "https://YOUR-WORKSPACE"
$env:DATABRICKS_CONFIG_PROFILE = "ekp-free"
databricks auth login --host $env:TF_VAR_databricks_host --profile ekp-free
terraform -chdir=terraform/databricks init
terraform -chdir=terraform/databricks validate
terraform -chdir=terraform/databricks plan -out databricks.tfplan
terraform -chdir=terraform/databricks apply databricks.tfplan
$jobId = terraform -chdir=terraform/databricks output -raw job_id
databricks jobs run-now $jobId --profile ekp-free
```

After the job succeeds, run `.\scripts\download-databricks-export.ps1 -Profile ekp-free` with a fresh destination. The helper uses the `gold_export_path` Terraform output. The fourth Python script supports a separate direct-load workflow and is not part of the serverless job.

The [AWS infrastructure](terraform/aws) and [S3 uploader](src/ekp/ingest/upload_to_s3.py) provide a separate ingestion option. Neither is required for the local demo.

### 3. Load the export and verify it

Confirm that your connection targets the intended test database. The default load truncates the staging and vector tables. The `--append` option retains existing rows and can introduce duplicates on repeated runs.

```powershell
.\.venv\Scripts\python.exe .\scripts\transfer-databricks-to-snowflake.py `
  .\data\export\gold `
  --expected-document aws-caf-security-perspective.pdf
```

Run the integration test in the same environment with the sample document loaded.

```powershell
$env:RUN_CLOUD_INTEGRATION = "1"
try {
    .\.venv\Scripts\python.exe -m pytest tests/test_cloud_integration.py -v
} finally {
    Remove-Item Env:RUN_CLOUD_INTEGRATION
}
```

To try the [SQL search example](sql/snowflake/004_semantic_search_example.sql), insert a query vector from the same model into the temporary table before running the ranking query.

### 4. Clean up

Check that the warehouse has suspended and stop any compute you started manually. For disposable Snowflake resources, inspect the proposed deletions with `terraform -chdir=terraform/snowflake plan -destroy` before deciding whether to remove them.

