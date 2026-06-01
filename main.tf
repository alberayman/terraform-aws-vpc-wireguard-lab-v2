# --- Fetch available AZs dynamically ---
data "aws_availability_zones" "available" {
  state = "available"
}

# --- VPC Module ---
# Source: https://registry.terraform.io/modules/terraform-aws-modules/vpc/aws/latest
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = var.project_name
  cidr = "10.0.0.0/16"

  azs             = slice(data.aws_availability_zones.available.names, 0, 3)
  public_subnets  = ["10.0.0.0/24", "10.0.1.0/24", "10.0.2.0/24"]
  private_subnets = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24"]

  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Project = var.project_name
  }
}

# --- SSH Key Pair ---
resource "aws_key_pair" "main" {
  key_name   = "${var.project_name}-key"
  public_key = file("~/.ssh/vpc-demo-key.pub")

  tags = {
    Name = "${var.project_name}-key"
  }
}

# --- Latest Amazon Linux 2023 AMI ---
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- Security Group for NGINX EC2 ---
resource "aws_security_group" "nginx" {
  name        = "${var.project_name}-nginx-sg"
  description = "Allow HTTP and SSH from within VPC only"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTP from within VPC only"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [module.vpc.vpc_cidr_block]
  }

  ingress {
    description = "SSH from within VPC only"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [module.vpc.vpc_cidr_block]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-nginx-sg"
  }
}

# --- NGINX EC2 in Private Subnet ---
resource "aws_instance" "nginx" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t2.micro"
  subnet_id              = module.vpc.private_subnets[0]
  vpc_security_group_ids = [aws_security_group.nginx.id]
  key_name               = aws_key_pair.main.key_name

  user_data = <<-EOF
    #!/bin/bash
    yum update -y
    yum install -y docker
    systemctl start docker
    systemctl enable docker
    docker run -d -p 80:80 --name nginx --restart always nginx
  EOF

  tags = {
    Name = "${var.project_name}-nginx"
  }
}

# --- Security Group for WireGuard EC2 ---
resource "aws_security_group" "wireguard" {
  name        = "${var.project_name}-wireguard-sg"
  description = "WireGuard VPN server"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "WireGuard VPN port"
    from_port   = 51820
    to_port     = 51820
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH for setup"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-wireguard-sg"
  }
}

# --- WireGuard EC2 in Public Subnet ---
resource "aws_instance" "wireguard" {
  ami                         = data.aws_ami.amazon_linux.id
  instance_type               = "t2.micro"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.wireguard.id]
  key_name                    = aws_key_pair.main.key_name
  source_dest_check           = false
  associate_public_ip_address = true

  user_data = <<-EOF
    #!/bin/bash
    yum update -y
    yum install -y wireguard-tools iptables

    wg genkey | tee /etc/wireguard/server-private.key | wg pubkey > /etc/wireguard/server-public.key
    chmod 600 /etc/wireguard/server-private.key

    SERVER_PRIVATE=$(cat /etc/wireguard/server-private.key)

    cat > /etc/wireguard/wg0.conf << WGCONF
    [Interface]
    PrivateKey = $SERVER_PRIVATE
    Address = 10.8.0.1/24
    ListenPort = 51820
    PostUp = iptables -A FORWARD -i wg0 -j ACCEPT; iptables -A FORWARD -o wg0 -j ACCEPT; iptables -t nat -A POSTROUTING -o enX0 -j MASQUERADE
    PostDown = iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -j ACCEPT; iptables -t nat -D POSTROUTING -o enX0 -j MASQUERADE

    [Peer]
    PublicKey = ${var.mac_public_key}
    AllowedIPs = 10.8.0.2/32
    WGCONF

    echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf
    sysctl -p

    ip route add 10.0.10.0/24 via 10.0.0.1
    echo "ip route add 10.0.10.0/24 via 10.0.0.1" >> /etc/rc.local
    chmod +x /etc/rc.local

    systemctl enable wg-quick@wg0
    systemctl start wg-quick@wg0
  EOF

  tags = {
    Name = "${var.project_name}-wireguard"
  }
}