# terraform-aws-vpc-wireguard-lab

Deploys a private AWS VPC with a WireGuard VPN server as the only entry point. The NGINX web server has no public IP and is unreachable from the internet — access is exclusively through the authenticated VPN tunnel. Everything is provisioned with Terraform.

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
│  │  Public Subnets                              │   │
│  │  10.0.0.0/24 · 10.0.1.0/24 · 10.0.2.0/24   │   │
│  │                                              │   │
│  │  ┌─────────────────┐   ┌─────────────────┐  │   │
│  │  │  WireGuard EC2  │   │   NAT Gateway   │  │   │
│  │  │  UDP :51820     │   │   + EIP         │  │   │
│  │  └────────┬────────┘   └────────┬────────┘  │   │
│  └───────────┼────────────────────│────────────┘   │
│              │ forwards + masquerade  │ outbound     │
│  ┌───────────┼────────────────────│────────────┐   │
│  │  Private Subnets               │            │   │
│  │  10.0.10.0/24 · 10.0.11.0/24 · 10.0.12.0/24│   │
│  │           ▼                                 │   │
│  │  ┌─────────────────┐                        │   │
│  │  │   NGINX EC2     │                        │   │
│  │  │   Docker :80    │──────────────────────► │   │
│  │  │   No public IP  │                        │   │
│  │  └─────────────────┘                        │   │
│  └─────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────┘
```

---

## What this builds

| Resource | Details |
|---|---|
| VPC | `10.0.0.0/16` across eu-west-1 |
| Public subnets | 3 subnets across 3 AZs — WireGuard and NAT Gateway live here |
| Private subnets | 3 subnets across 3 AZs — NGINX lives here |
| Internet Gateway | Outbound path for public subnet |
| NAT Gateway | Outbound internet for private EC2 (docker pull, yum) |
| WireGuard EC2 | VPN entry point, `t2.micro`, public IP |
| NGINX EC2 | Web server in Docker, `t2.micro`, no public IP |

All networking is handled by the community module `terraform-aws-modules/vpc/aws`.

---

## Prerequisites

| Tool | Install | Verify |
|---|---|---|
| Terraform ≥ 1.5 | `brew install hashicorp/tap/terraform` | `terraform -v` |
| AWS CLI v2 | `brew install awscli` | `aws sts get-caller-identity` |
| WireGuard tools | `brew install wireguard-tools` | `wg --version` |

Configure AWS credentials before running Terraform:

```bash
aws configure
```

---

## Usage

### 1 — Generate keys

```bash
# SSH key for EC2 access
ssh-keygen -t ed25519 -f ~/.ssh/vpc-demo-key -C "vpc-demo"

# WireGuard key pair for your Mac
wg genkey | tee ~/.ssh/mac-private.key | wg pubkey > ~/.ssh/mac-public.key
```

### 2 — Deploy

```bash
git clone https://github.com/alberayman/terraform-aws-vpc-wireguard-lab.git
cd terraform-aws-vpc-wireguard-lab
terraform init
terraform apply -var="mac_public_key=$(cat ~/.ssh/mac-public.key)"
```

Note the outputs:

```
nginx_private_ip    = "10.0.10.x"
wireguard_public_ip = "x.x.x.x"
```

### 3 — Get the WireGuard server public key

Wait ~2 minutes for the EC2 boot script to complete, then:

```bash
ssh -i ~/.ssh/vpc-demo-key ec2-user@<wireguard_public_ip>
sudo cat /etc/wireguard/server-public.key
```

### 4 — Configure WireGuard client (macOS)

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

sudo wg-quick up wg0
sudo wg show   # confirm: latest handshake: X seconds ago
```

### 5 — Verify

Open your browser and go to `http://<nginx_private_ip>` — you should see the NGINX welcome page.

Disconnect the VPN and try again — the page becomes unreachable.

```bash
sudo wg-quick down wg0
```

---

## Variables

| Name | Type | Default | Description |
|---|---|---|---|
| `region` | `string` | `eu-west-1` | AWS region |
| `project_name` | `string` | `vpc-demo` | Prefix for all resource names |
| `mac_public_key` | `string` | required | WireGuard public key of your client |

---

## Outputs

| Name | Description |
|---|---|
| `vpc_id` | VPC ID |
| `public_subnets` | List of public subnet IDs |
| `private_subnets` | List of private subnet IDs |
| `nginx_private_ip` | Private IP of the NGINX EC2 |
| `wireguard_public_ip` | Public IP of the WireGuard server |

---

## Security decisions

| Decision | Reason |
|---|---|
| NGINX has no public IP | Unreachable from the internet under any circumstance |
| NGINX security group locked to VPC CIDR | Only resources inside the VPC can reach ports 80 and 22 |
| WireGuard is the only entry point | All access goes through an authenticated encrypted tunnel |
| `source_dest_check = false` | Required for the WireGuard EC2 to forward packets — AWS drops forwarded packets by default |
| `iptables MASQUERADE` | Rewrites the VPN client source IP so NGINX knows how to route the reply back |
| ICMP not open on NGINX | Not needed for HTTP — use `curl` for connectivity testing |

---

## Cost

These resources incur charges while running:

| Resource | Cost |
|---|---|
| NAT Gateway | ~$0.045/hr + $0.045/GB |
| WireGuard EC2 (t2.micro) | Free tier / ~$0.013/hr |
| NGINX EC2 (t2.micro) | Free tier / ~$0.013/hr |

**Destroy when not in use.**

---

## Cleanup

```bash
sudo wg-quick down wg0
terraform destroy -var="mac_public_key=$(cat ~/.ssh/mac-public.key)"
```