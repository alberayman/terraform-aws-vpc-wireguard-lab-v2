# terraform-aws-vpc-wireguard-lab

A production-pattern AWS infrastructure lab built entirely with Terraform. Deploys a private VPC with a WireGuard VPN server as the only entry point — no application server is publicly reachable.

---

## Architecture

```
Your Laptop (10.8.0.2)
        │
        │  WireGuard tunnel (UDP 51820, encrypted)
        ▼
┌─────────────────────────────────────────────────────┐
│  VPC  10.0.0.0/16  (eu-west-1)                      │
│                                                     │
│  ┌──────────────────────────────────────────────┐   │
│  │  Public Subnets (10.0.0.0/24 - 10.0.2.0/24) │   │
│  │                                              │   │
│  │  ┌─────────────────┐     ┌───────────────┐  │   │
│  │  │  WireGuard EC2  │     │  NAT Gateway  │  │   │
│  │  │  (VPN entry)    │     │               │  │   │
│  │  └────────┬────────┘     └───────────────┘  │   │
│  └───────────┼──────────────────────────────────┘   │
│              │ IP forwarding + NAT masquerade        │
│  ┌───────────┼──────────────────────────────────┐   │
│  │  Private Subnets (10.0.10.0/24-10.0.12.0/24)│   │
│  │           ▼                                  │   │
│  │  ┌─────────────────┐                         │   │
│  │  │   NGINX EC2     │                         │   │
│  │  │  (Docker:80)    │                         │   │
│  │  │  No public IP   │                         │   │
│  │  └─────────────────┘                         │   │
│  └──────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────┘
```

**Traffic flow:** Laptop → WireGuard VPN (public subnet) → NGINX (private subnet) → Docker → port 80

---

## What this project demonstrates

- **Infrastructure as Code** — full AWS stack in Terraform, one-command deploy and destroy
- **AWS Networking** — VPC design, subnet tiers, IGW, NAT Gateway, route tables, security groups
- **Terraform modules** — community module (`terraform-aws-modules/vpc`) replacing 15+ raw resources
- **Security design** — zero public exposure on app server, VPN-only access, least-privilege security groups
- **Linux networking** — IP forwarding, iptables NAT masquerade, routing tables
- **Docker** — container deployment via cloud-init `user_data`, restart policies, port mapping
- **WireGuard VPN** — key exchange, peer configuration, macOS client setup

---

## Prerequisites

| Tool | Install | Verify |
|---|---|---|
| Terraform ≥ 1.5 | [terraform.io](https://developer.hashicorp.com/terraform/install) | `terraform -v` |
| AWS CLI v2 | [aws.amazon.com](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) | `aws sts get-caller-identity` |
| WireGuard tools | `brew install wireguard-tools` | `wg --version` |
| SSH key pair | see step 1 below | `ls ~/.ssh/vpc-demo-key*` |

AWS credentials must be configured (`aws configure`) with permissions to create VPC, EC2, and IAM resources.

---

## Project structure

```
terraform-aws-vpc-wireguard-lab/
├── main.tf                   # VPC module + EC2 + security groups
├── variables.tf              # Input variables
├── outputs.tf                # Output values
├── providers.tf              # AWS provider + Terraform version lock
├── terraform.tfvars.example  # Example variable values (copy to terraform.tfvars)
├── .gitignore                # Excludes state files, secrets, and lock files
├── README.md                 # This file
└── CONTRIBUTING.md           # Extension guide
```

---

## Usage

### Step 1 — Generate SSH and WireGuard keys

```bash
# SSH key for EC2 access
ssh-keygen -t ed25519 -f ~/.ssh/vpc-demo-key -C "vpc-demo"

# WireGuard key pair for your client
wg genkey | tee ~/.ssh/mac-private.key | wg pubkey > ~/.ssh/mac-public.key
```

### Step 2 — Clone and initialise

```bash
git clone https://github.com/alberayman/terraform-aws-vpc-wireguard-lab.git
cd terraform-aws-vpc-wireguard-lab
terraform init
```

`terraform init` downloads the `terraform-aws-modules/vpc` community module automatically.

### Step 3 — Deploy

```bash
terraform apply -var="mac_public_key=$(cat ~/.ssh/mac-public.key)"
```

Type `yes` when prompted. Deployment takes approximately 3 minutes — the NAT Gateway is the slowest resource.

Expected outputs:

```
nginx_private_ip    = "10.0.10.x"
private_subnets     = ["subnet-...", "subnet-...", "subnet-..."]
public_subnets      = ["subnet-...", "subnet-...", "subnet-..."]
vpc_id              = "vpc-..."
wireguard_public_ip = "x.x.x.x"
```

### Step 4 — Configure WireGuard client (macOS)

Fetch the server's public key:

```bash
ssh -i ~/.ssh/vpc-demo-key ec2-user@<wireguard_public_ip>
sudo cat /etc/wireguard/server-public.key
```

Create the client config:

```bash
sudo bash -c "cat > /etc/wireguard/wg0.conf << EOF
[Interface]
PrivateKey = $(cat ~/.ssh/mac-private.key)
Address = 10.8.0.2/24
DNS = 8.8.8.8

[Peer]
PublicKey = <server-public-key>
Endpoint = <wireguard_public_ip>:51820
AllowedIPs = 10.8.0.0/24, 10.0.0.0/16
PersistentKeepalive = 25
EOF"
```

Connect:

```bash
sudo wg-quick up wg0
```

Verify the tunnel:

```bash
sudo wg show
# Look for: latest handshake: X seconds ago
```

### Step 5 — Verify NGINX

Open your browser and navigate to:

```
http://<nginx_private_ip>
```

You should see the NGINX welcome page. The server is only reachable through the VPN — try disconnecting WireGuard and the page will stop loading.

### Step 6 — Disconnect VPN

```bash
sudo wg-quick down wg0
```

---

## Variables

| Name | Type | Default | Description |
|---|---|---|---|
| `region` | `string` | `eu-west-1` | AWS region to deploy into |
| `project_name` | `string` | `vpc-demo` | Prefix applied to all resource names and tags |
| `mac_public_key` | `string` | — | WireGuard public key of your client machine |

Copy `terraform.tfvars.example` to `terraform.tfvars` and fill in your values. The `terraform.tfvars` file is excluded from git via `.gitignore`.

---

## Outputs

| Name | Description |
|---|---|
| `vpc_id` | ID of the created VPC |
| `public_subnets` | List of public subnet IDs (3 across 3 AZs) |
| `private_subnets` | List of private subnet IDs (3 across 3 AZs) |
| `nginx_private_ip` | Private IP of the NGINX EC2 instance |
| `wireguard_public_ip` | Public IP of the WireGuard VPN server |

---

## Security notes

| Decision | Reason |
|---|---|
| NGINX EC2 has no public IP | Not reachable from the internet under any circumstance |
| NGINX security group locked to VPC CIDR | Only resources inside the VPC can reach port 80 or 22 |
| WireGuard is the only entry point | All application access goes through an authenticated encrypted tunnel |
| `source_dest_check = false` on WireGuard EC2 | Required for packet forwarding — AWS drops forwarded packets by default |
| ICMP not open on NGINX | Not required for HTTP; use `curl` for connectivity testing |
| SSH on WireGuard open to `0.0.0.0/0` | Acceptable for a lab — lock to your IP or use SSM in production (see CONTRIBUTING.md) |

---

## Cost estimate

These resources incur charges while running:

| Resource | Approximate cost |
|---|---|
| NAT Gateway | ~$0.045/hr + $0.045/GB data |
| WireGuard EC2 (t2.micro) | Free tier eligible / ~$0.013/hr |
| NGINX EC2 (t2.micro) | Free tier eligible / ~$0.013/hr |
| Elastic IP (attached to NAT) | Free while attached |

**Always destroy resources when not in use.**

---

## Cleanup

```bash
# Disconnect VPN first
sudo wg-quick down wg0

# Destroy all AWS resources
terraform destroy -var="mac_public_key=$(cat ~/.ssh/mac-public.key)"
```

All 28 resources will be removed. Verify in the AWS console that no VPC or EC2 instances remain.

---

## Extending this project

See [CONTRIBUTING.md](CONTRIBUTING.md) for guides on:

- Adding multiple WireGuard peers
- Locking SSH to a specific IP
- High-availability WireGuard with an ASG and NLB
- HTTPS with ACM and an Application Load Balancer
- Remote Terraform state with S3 and DynamoDB
- Splitting into reusable child modules

---

## Learning path

This project is part of a DevOps learning journey. Related next steps:

- Add a remote S3 backend for state management
- Replace the `user_data` bootstrap with Ansible
- Add a CI/CD pipeline (GitHub Actions) to run `terraform plan` on pull requests
- Deploy a second private service and route traffic through an internal load balancer