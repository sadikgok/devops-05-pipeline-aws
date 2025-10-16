# -----------------------------------------------------------------------------
# 1. Ağ Altyapısı (VPC, Subnet, Internet Gateway)
# -----------------------------------------------------------------------------

# Yeni bir VPC oluştur
resource "aws_vpc" "monitoring_vpc" {
  cidr_block           = "10.1.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = {
    Name = "Monitoring-VPC"
  }
}

# Genel (Public) bir Subnet oluştur (Tüm kaynakları burada yayınlayacağız)
resource "aws_subnet" "monitoring_subnet" {
  vpc_id                  = aws_vpc.monitoring_vpc.id
  cidr_block              = "10.1.1.0/24"
  map_public_ip_on_launch = true # EC2'ler için otomatik Public IP atama
  tags = {
    Name = "Monitoring-Public-Subnet"
  }
}

# Internet Gateway oluştur (VPC'nin dış dünya ile konuşmasını sağlar)
resource "aws_internet_gateway" "monitoring_igw" {
  vpc_id = aws_vpc.monitoring_vpc.id
  tags = {
    Name = "Monitoring-IGW"
  }
}

# Route Table oluştur ve Internet Gateway'e yönlendir
resource "aws_route_table" "monitoring_rt" {
  vpc_id = aws_vpc.monitoring_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.monitoring_igw.id
  }

  tags = {
    Name = "Monitoring-Route-Table"
  }
}

# Route Table'ı Subnet'e bağla
resource "aws_route_table_association" "monitoring_rta" {
  subnet_id      = aws_subnet.monitoring_subnet.id
  route_table_id = aws_route_table.monitoring_rt.id
}

# -----------------------------------------------------------------------------
# 2. Güvenlik Grubu (Security Group)
# -----------------------------------------------------------------------------

resource "aws_security_group" "My-Monitoring-Server-SG" {
  name        = "My-Monitoring-Server-SG"
  description = "Allow inbound traffic for Monitoring Server ports"
  vpc_id      = aws_vpc.monitoring_vpc.id # 👈 Yeni oluşturulan VPC'ye bağlandı

  ingress = [
    for port in [22, 80, 443, 9090, 9100, 3000] : {
      description       = "inbound rules"
      from_port         = port
      to_port           = port
      protocol          = "tcp"
      cidr_blocks       = ["0.0.0.0/0"]
      ipv6_cidr_blocks  = []
      prefix_list_ids   = []
      security_groups   = []
      self              = false
    }
  ]

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "My-Monitoring-Server-SG"
  }
}

# -----------------------------------------------------------------------------
# 3. EC2 Instance
# -----------------------------------------------------------------------------

resource "aws_instance" "web" {
  # ⚠️ AMI ID'sini kullanacağınız AWS Bölgesine (Region) göre güncelleyin!
  ami                    = "ami-0a716d3f3b16d290c" 
  instance_type          = "t3.xlarge"
  key_name               = "jenkins-auto-key" # ⚠️ AWS'de bu key'in varlığını kontrol edin.
  subnet_id              = aws_subnet.monitoring_subnet.id # 👈 Otomatik oluşturulan Subnet'e bağlandı
  vpc_security_group_ids = [aws_security_group.My-Monitoring-Server-SG.id]
  user_data              = templatefile("./03_install.sh", {}) # ⚠️ 03_install.sh dosyasının varlığını kontrol edin.

  tags = {
    Name = "My-Monitoring-Server"
  }

  root_block_device {
    volume_size = 20
  }
}

# -----------------------------------------------------------------------------
# 4. Bütçe Tanımı
# -----------------------------------------------------------------------------

resource "aws_budgets_budget" "budget-ec2" {
  name          = "my-monthly-budget"
  budget_type   = "COST"
  limit_amount  = "80"
  limit_unit    = "USD"
  # Düzeltildi: ISO 8601 formatı (YYYY-MM-DDTHH:MM:SSZ) kullanıldı.
  time_period_start = "2025-10-01_00:00" 
  time_unit         = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 70
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = ["sadik.gok@gmail.com"] # ⚠️ Lütfen e-posta adresini kontrol edin.
  }
}

# -----------------------------------------------------------------------------
# 5. Elastic IP ve Bağlantısı
# -----------------------------------------------------------------------------

resource "aws_eip" "monitoring_eip" {
  domain = "vpc"
  tags = {
    Name = "Monitoring-EIP"
  }
}

resource "aws_eip_association" "monitoring_eip_assoc" {
  instance_id   = aws_instance.web.id
  allocation_id = aws_eip.monitoring_eip.id
}

# -----------------------------------------------------------------------------
# 6. Çıktı (Elastic IP Adresi)
# -----------------------------------------------------------------------------

output "monitoring_public_ip" {
  description = "Elastic IP address of the Monitoring Server"
  value       = aws_eip.monitoring_eip.public_ip
}