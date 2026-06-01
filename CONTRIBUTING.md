# Contributing & Extension Guide

This document describes how to extend the project beyond its current scope.
The baseline deploys a single WireGuard peer and a single NGINX instance.
The extensions below are independent — apply any combination of them.

---

## Table of Contents

1. [Adding more WireGuard peers](#1-adding-more-wireguard-peers)
2. [Restricting SSH access to a known IP](#2-restricting-ssh-access-to-a-known-ip)
3. [High-availability WireGuard across multiple AZs](#3-high-availability-wireguard-across-multiple-azs)
4. [HTTPS with ACM and an Application Load Balancer](#4-https-with-acm-and-an-application-load-balancer)
5. [Remote state with S3 and DynamoDB](#5-remote-state-with-s3-and-dynamodb)
6. [Structuring the project as Terraform modules](#6-structuring-the-project-as-terraform-modules)
7. [Code style conventions](#7-code-style-conventions)

---

## 1. Adding more WireGuard peers

Each WireGuard peer needs its own `[Peer]` block in `/etc/wireguard/wg0.conf` and a unique
IP in the `10.8.0.0/24` VPN subnet.

**Option A — Extend the user_data template**

Add variables for a list of peer public keys:

```hcl
# variables.tf
variable "wireguard_peers" {
  description = "Map of peer name → WireGuard public key and VPN IP."
  type = map(object({
    public_key  = string
    allowed_ips = string   # e.g. "10.8.0.3/32"
  }))
  default = {}
}
```

Then generate peer blocks in `main.tf` using `templatefile()`:

```hcl
# wg0.conf.tftpl
%{ for name, peer in peers ~}
[Peer]
# ${name}
PublicKey = ${peer.public_key}
AllowedIPs = ${peer.allowed_ips}

%{ endfor ~}
```

```hcl
user_data = templatefile("wg0.conf.tftpl", {
  server_private_key = "..."   # still generated on the server
  peers              = var.wireguard_peers
})
```

**Option B — Post-provisioning via SSM or Ansible**

Keep `user_data` minimal and use AWS Systems Manager Run Command or an Ansible playbook
to push additional peer blocks after the server is running. This avoids replacing the
instance every time the peer list changes.

---

## 2. Restricting SSH access to a known IP

The current WireGuard security group allows SSH from `0.0.0.0/0`.
Lock this down to your workstation IP before putting the project in a shared AWS account:

```hcl
# variables.tf
variable "admin_cidr_block" {
  description = "CIDR allowed SSH access to the WireGuard server. Example: \"203.0.113.10/32\"."
  type        = string
}
```

```hcl
# main.tf — replace the SSH ingress rule in aws_security_group.wireguard
ingress {
  description = "SSH from admin workstation only"
  from_port   = 22
  to_port     = 22
  protocol    = "tcp"
  cidr_blocks = [var.admin_cidr_block]
}
```

Alternatively, remove the SSH rule entirely once the WireGuard tunnel is operational and
use Session Manager (SSM) to connect without opening port 22 at all.

---

## 3. High-availability WireGuard across multiple AZs

The current design is a single point of failure: if the WireGuard EC2 terminates, VPN
access is lost. A resilient architecture uses an Auto Scaling Group (ASG) with a target
capacity of 1 plus a Network Load Balancer (NLB) in front of it.

Key changes required:

- Replace `aws_instance.wireguard` with `aws_autoscaling_group` (desired=1, min=1, max=1).
- Create an `aws_lb` (type = `network`) and an `aws_lb_target_group` for UDP/51820.
- Store the WireGuard server private key in **AWS Secrets Manager** or **SSM Parameter
  Store** (SecureString) so replacement instances always boot with the same key.
  The client configuration does not change when the server instance is replaced.
- Associate an **Elastic IP** with the NLB static IP, or use a Route 53 ALIAS record
  pointing to the NLB DNS name, so the client endpoint is stable.

---

## 4. HTTPS with ACM and an Application Load Balancer

To expose NGINX over HTTPS instead of plain HTTP:

1. Register or import a certificate in **AWS Certificate Manager (ACM)**.
2. Deploy an **Application Load Balancer** (ALB) in the public subnets.
3. Add an HTTPS listener (port 443) that forwards to a target group containing the NGINX
   instance on port 80.
4. Update the NGINX security group to allow port 80 from the ALB security group only
   (remove the VPC-wide ingress rule).
5. Optionally add an HTTP → HTTPS redirect listener on port 80.

Terraform resources needed: `aws_lb`, `aws_lb_listener`, `aws_lb_target_group`,
`aws_lb_target_group_attachment`, `aws_acm_certificate`, `aws_acm_certificate_validation`.

---

## 5. Remote state with S3 and DynamoDB

Local state (`terraform.tfstate`) is unsuitable for teams or CI/CD pipelines because it
cannot be shared and provides no locking.

**Step 1** — Create the backend resources (do this once, outside of this repo, or with a
separate Terraform root module):

```bash
aws s3api create-bucket --bucket my-tf-state-bucket --region eu-west-1 \
  --create-bucket-configuration LocationConstraint=eu-west-1
aws s3api put-bucket-versioning --bucket my-tf-state-bucket \
  --versioning-configuration Status=Enabled
aws dynamodb create-table --table-name tf-state-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST
```

**Step 2** — Add a `backend` block to `providers.tf`:

```hcl
terraform {
  backend "s3" {
    bucket         = "my-tf-state-bucket"
    key            = "aws-vpc-project/terraform.tfstate"
    region         = "eu-west-1"
    dynamodb_table = "tf-state-lock"
    encrypt        = true
  }
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
```

**Step 3** — Run `terraform init` to migrate local state to S3.

---

## 6. Structuring the project as Terraform modules

As the project grows, split resources into reusable child modules:

```
.
├── main.tf              # Root module — calls child modules
├── variables.tf
├── outputs.tf
├── providers.tf
└── modules/
    ├── vpc/             # VPC, subnets, IGW, NAT GW, route tables
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    ├── wireguard/       # EC2, security group, key pair
    │   ├── main.tf
    │   ├── variables.tf
    │   └── outputs.tf
    └── nginx/           # EC2, security group
        ├── main.tf
        ├── variables.tf
        └── outputs.tf
```

The root `main.tf` then becomes a thin orchestrator:

```hcl
module "vpc" {
  source       = "./modules/vpc"
  project_name = var.project_name
  region       = var.region
}

module "wireguard" {
  source           = "./modules/wireguard"
  project_name     = var.project_name
  vpc_id           = module.vpc.vpc_id
  public_subnet_id = module.vpc.public_subnet_ids[0]
  mac_public_key   = var.mac_public_key
}

module "nginx" {
  source            = "./modules/nginx"
  project_name      = var.project_name
  vpc_id            = module.vpc.vpc_id
  private_subnet_id = module.vpc.private_subnet_ids[0]
}
```

---

## 7. Code style conventions

Follow these conventions when submitting changes:

- **One resource per logical concern.** Keep networking, compute, and security group
  resources in separate clearly labelled sections within `main.tf`, or split into separate
  files (`networking.tf`, `compute.tf`, `security_groups.tf`) when the file exceeds ~200 lines.
- **All variables must have a `description`.** Terraform will warn on plan if missing.
- **All outputs must have a `description`.** Required for module consumers.
- **Use `terraform fmt`** before committing. The canonical formatter prevents noise in diffs.
- **Use `terraform validate`** to catch syntax errors before opening a PR.
- **Prefer `count` for homogeneous resources** (same type, same config) and `for_each`
  for heterogeneous maps (different names or CIDRs per item).
- **Never hardcode AMI IDs or AZ names.** Use `data` sources so the configuration
  remains portable across regions.
- **Tag every resource** with at minimum `Name` and, optionally, `Environment` and
  `ManagedBy = "terraform"`.