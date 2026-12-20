terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "name_prefix" {
  description = "Prefix for RDS and ElastiCache resources."
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "data_subnet_ids" {
  description = "Isolated private data subnet IDs."
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to reach PostgreSQL (5432) and Redis (6379) — typically private VPC CIDR."
  type        = list(string)
}

variable "kms_key_arn" {
  description = "In-region KMS key for encrypting RDS, backups, and ElastiCache at rest."
  type        = string
}

variable "multi_az" {
  description = "Enable Multi-AZ for HA (true for production and 99.95% dedicated tenants)."
  type        = bool
  default     = true
}

variable "db_instance_class" {
  type    = string
  default = "db.m6g.large"
}

variable "db_allocated_storage_gb" {
  type    = number
  default = 100
}

variable "db_name" {
  type    = string
  default = "appdb"
}

variable "db_username" {
  type    = string
  default = "appadmin"
}

variable "backup_retention_days" {
  description = "Automated backup / PITR retention inside the SAME region (no cross-region copy for EU)."
  type        = number
  default     = 14
}

variable "redis_node_type" {
  type    = string
  default = "cache.r7g.large"
}

variable "redis_num_cache_clusters" {
  description = "Number of Redis nodes in the replication group (>= 2 for automatic failover)."
  type        = number
  default     = 2
}

resource "aws_db_subnet_group" "postgres" {
  name       = "${var.name_prefix}-pg-subnets"
  subnet_ids = var.data_subnet_ids
}

resource "aws_security_group" "postgres" {
  name        = "${var.name_prefix}-pg-sg"
  description = "Allow PostgreSQL access only from VPC private app network."
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_db_instance" "postgres" {
  identifier                    = "${var.name_prefix}-postgres"
  engine                        = "postgres"
  engine_version                = "16.4"
  instance_class                = var.db_instance_class
  allocated_storage             = var.db_allocated_storage_gb
  max_allocated_storage         = var.db_allocated_storage_gb * 3
  storage_type                  = "gp3"
  storage_encrypted             = true
  kms_key_id                    = var.kms_key_arn
  db_name                       = var.db_name
  username                      = var.db_username
  manage_master_user_password   = true
  master_user_secret_kms_key_id = var.kms_key_arn

  db_subnet_group_name      = aws_db_subnet_group.postgres.name
  vpc_security_group_ids    = [aws_security_group.postgres.id]
  multi_az                  = var.multi_az
  publicly_accessible       = false
  backup_retention_period   = var.backup_retention_days
  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.name_prefix}-postgres-final"

  enabled_cloudwatch_logs_exports = ["postgresql"]
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "${var.name_prefix}-redis-subnets"
  subnet_ids = var.data_subnet_ids
}

resource "aws_security_group" "redis" {
  name        = "${var.name_prefix}-redis-sg"
  description = "Allow Redis access only from VPC private app network."
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = "${var.name_prefix}-redis"
  description                = "Redis queue and cache for ${var.name_prefix}"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = var.redis_node_type
  num_cache_clusters         = var.redis_num_cache_clusters
  port                       = 6379
  subnet_group_name          = aws_elasticache_subnet_group.redis.name
  security_group_ids         = [aws_security_group.redis.id]
  automatic_failover_enabled = var.redis_num_cache_clusters > 1
  multi_az_enabled           = var.multi_az && var.redis_num_cache_clusters > 1
  at_rest_encryption_enabled = true
  kms_key_id                 = var.kms_key_arn
  transit_encryption_enabled = true
  snapshot_retention_limit   = 7
}

output "postgres_endpoint" {
  value = aws_db_instance.postgres.endpoint
}

output "postgres_address" {
  value = aws_db_instance.postgres.address
}

output "postgres_master_secret_arn" {
  value = aws_db_instance.postgres.master_user_secret[0].secret_arn
}

output "redis_primary_endpoint" {
  value = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "redis_port" {
  value = 6379
}
