variable "databricks_host" {
  type        = string
  description = "Workspace URL."
}

variable "databricks_token" {
  type      = string
  sensitive = true
  default   = null
}

variable "catalog_name" {
  type    = string
  default = "workspace"
}

variable "schema_name" {
  type    = string
  default = "default"
}

variable "volume_name" {
  type    = string
  default = "ekp_documents"
}

variable "job_name" {
  type    = string
  default = "ekp-rag-ingestion-pipeline"
}

variable "job_source_path" {
  type    = string
  default = "/Shared/ekp"
}

variable "embedding_model" {
  type    = string
  default = "BAAI/bge-small-en-v1.5"
}
