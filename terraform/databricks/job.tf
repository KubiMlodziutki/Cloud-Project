locals {
  root    = abspath("${path.module}/../..")
  raw     = "${databricks_volume.docs.volume_path}/raw"
  bronze  = "${databricks_volume.docs.volume_path}/bronze"
  silver  = "${databricks_volume.docs.volume_path}/silver"
  gold    = "${databricks_volume.docs.volume_path}/gold"
  parse   = "jobs/databricks/01_parse_documents.py"
  chunk   = "jobs/databricks/02_chunk_documents.py"
  embed   = "jobs/databricks/03_generate_embeddings.py"
  sources = toset([local.parse, local.chunk, local.embed, "src/ekp/parsing/parsers.py", "src/ekp/processing/chunking.py", "src/ekp/embeddings/embedder.py"])
}

resource "databricks_volume" "docs" {
  catalog_name = var.catalog_name
  schema_name  = var.schema_name
  name         = var.volume_name
  volume_type  = "MANAGED"
}

resource "databricks_file" "sample" {
  source = "${local.root}/data/sample_docs/aws-caf-security-perspective.pdf"
  path   = "${local.raw}/aws-caf-security-perspective.pdf"
}

resource "databricks_workspace_file" "code" {
  for_each = local.sources
  source   = "${local.root}/${each.key}"
  path     = "${trimsuffix(trimprefix(var.job_source_path, "/Workspace"), "/")}/${each.key}"
}

resource "databricks_job" "ekp_rag_ingestion_pipeline" {
  name                = var.job_name
  max_concurrent_runs = 1
  performance_target  = "STANDARD"
  depends_on          = [databricks_file.sample, databricks_workspace_file.code]

  environment {
    environment_key = "ekp"
    spec {
      environment_version = "4"
      dependencies        = ["pymupdf", "beautifulsoup4", "markdown-it-py", "sentence-transformers"]
    }
  }

  task {
    task_key        = "parse"
    environment_key = "ekp"
    spark_python_task {
      python_file = databricks_workspace_file.code[local.parse].workspace_path
      parameters  = ["--input-path", local.raw, "--output-path", local.bronze]
    }
  }

  task {
    task_key        = "chunk"
    environment_key = "ekp"
    depends_on { task_key = "parse" }
    spark_python_task {
      python_file = databricks_workspace_file.code[local.chunk].workspace_path
      parameters  = ["--input-path", local.bronze, "--output-path", local.silver]
    }
  }

  task {
    task_key        = "embeddings"
    environment_key = "ekp"
    depends_on { task_key = "chunk" }
    spark_python_task {
      python_file = databricks_workspace_file.code[local.embed].workspace_path
      parameters  = ["--input-path", local.silver, "--output-path", local.gold, "--batch-size", "16", "--model", var.embedding_model]
    }
  }
}
