output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "public_subnets" {
  description = "List of public subnet IDs"
  value       = module.vpc.public_subnets
}

output "private_subnets" {
  description = "List of private subnet IDs"
  value       = module.vpc.private_subnets
}

output "nginx_private_ip" {
  description = "Private IP of NGINX EC2"
  value       = aws_instance.nginx.private_ip
}

output "wireguard_public_ip" {
  description = "Public IP of WireGuard server"
  value       = aws_instance.wireguard.public_ip
}