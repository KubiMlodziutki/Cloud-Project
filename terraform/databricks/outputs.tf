output "job_id" {
  value = databricks_job.ekp_rag_ingestion_pipeline.id
}

output "gold_export_path" {
  value = local.gold
}
