variable "region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-west-1"
}

variable "project_name" {
  description = "Used to prefix all resource names"
  type        = string
  default     = "vpc-demo"
}

variable "mac_public_key" {
  description = "WireGuard public key of your Mac client"
  type        = string
}