# -----------------------------------------------------------------------------
# 0. PROVIDER TANIMI
# -----------------------------------------------------------------------------
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# Configure the AWS Provider
provider "aws" {
  region = "eu-north-1"
    access_key = "aaaaaaaaaaaaaaaaaaaaaaaaaa"
    secret_key = "aaaaaaaaaaaaaaaaaaaaaaaaaaa"
}

# -----------------------------------------------------------------------------
# 1. Key Pair Oluşturma ve Özel Anahtarı Kaydetme (YENİ EKLENEN KISIM)
# -----------------------------------------------------------------------------

# Adım 1: Yeni bir RSA Özel Anahtarı oluşturur.
resource "tls_private_key" "jenkins_key" {
  algorithm = "RSA"
  rsa_bits  = 4096 # Güvenlik için 4096 bit kullanılması önerilir
}

# Adım 2: Oluşturulan Public Key'i AWS Key Pair olarak yükler.
resource "aws_key_pair" "jenkins_keypair" {
  key_name   = "jenkins-auto-key" # AWS'de görünecek isim
  public_key = tls_private_key.jenkins_key.public_key_openssh
}

# Adım 3: Özel Anahtarı yerel diske kaydeder (Bu, SSH için GEREKLİDİR!)
resource "local_file" "jenkins_key_file" {
  content  = tls_private_key.jenkins_key.private_key_pem
  filename = "jenkins-auto-key.pem" # Dosya adı
  # Linux/macOS için izinleri ayarla: 0400 (sadece okuma)
  file_permission = "0400" 
}

# -----------------------------------------------------------------------------
# 2. AWS Data Source Tanımı (AZ'leri Çekmek İçin)
# -----------------------------------------------------------------------------

# Mevcut bölgedeki ilk iki Kullanılabilirlik Alanını (AZ) almak için kullanılır.
data "aws_availability_zones" "available" {
  state = "available"
}

# -----------------------------------------------------------------------------
# 3. VPC, Subnet, Route Table Tanımı
# -----------------------------------------------------------------------------
# Yeni bir VPC oluştur 
resource "aws_vpc" "jenkins_vpc" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "Jenkins-Server-VPC"
  }
}

# Internet Gateway (Internet erişimi için)
resource "aws_internet_gateway" "jenkins_igw" {
  vpc_id = aws_vpc.jenkins_vpc.id

  tags = {
    Name = "Jenkins-Server-IGW"
  }
}

# Public Subnet oluştur (EC2'nin başlatılacağı yer)
# 1. Public Subnet oluştur (AZ 1)
resource "aws_subnet" "jenkins_subnet_public_az1" {
  vpc_id                  = aws_vpc.jenkins_vpc.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0] # İlk AZ'ye atama
  map_public_ip_on_launch = true 

  tags = {
    Name = "Jenkins-Server-Public-Subnet-AZ1"
  }
}

# 2. Public Subnet oluştur (AZ 2) - EKS için zorunlu
resource "aws_subnet" "jenkins_subnet_public_az2" {
  vpc_id                  = aws_vpc.jenkins_vpc.id
  cidr_block              = "10.0.2.0/24" # Farklı CIDR bloğu kullanın
  availability_zone       = data.aws_availability_zones.available.names[1] # İkinci AZ'ye atama
  map_public_ip_on_launch = true 

  tags = {
    Name = "Jenkins-Server-Public-Subnet-AZ2"
  }
}

# Public Route Table (İnternet trafiğini Internet Gateway'e yönlendirir)
resource "aws_route_table" "jenkins_public_rt" {
  vpc_id = aws_vpc.jenkins_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.jenkins_igw.id
  }

  tags = {
    Name = "Jenkins-Server-Public-RT"
  }
}

# Subnet'i Route Table ile ilişkilendir
# Subnet 1'i Route Table ile ilişkilendir (İsim değişti)
resource "aws_route_table_association" "jenkins_public_assoc_az1" {
  subnet_id      = aws_subnet.jenkins_subnet_public_az1.id
  route_table_id = aws_route_table.jenkins_public_rt.id
}

# Subnet 2'yi Route Table ile ilişkilendir (YENİ)
resource "aws_route_table_association" "jenkins_public_assoc_az2" {
  subnet_id      = aws_subnet.jenkins_subnet_public_az2.id
  route_table_id = aws_route_table.jenkins_public_rt.id
}

# -----------------------------------------------------------------------------
# 2. Güvenlik Grubu (Security Group) Tanımı
# -----------------------------------------------------------------------------

resource "aws_security_group" "My-Jenkins-Server-SG" {
  name        = "My-Jenkins-Server-SG"
  description = "Allow required traffic for Jenkins and development tools"
  vpc_id      = aws_vpc.jenkins_vpc.id 

  ingress = [
    for port in [22, 80, 443, 8080, 9000, 3000] : {
      description      = "Inbound rule for Port ${port}"
      from_port        = port
      to_port          = port
      protocol         = "tcp"
      cidr_blocks      = ["0.0.0.0/0"] 
      ipv6_cidr_blocks = []
      prefix_list_ids  = []
      security_groups  = []
      self             = false
    }
  ]

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1" # Tüm protokollere izin ver
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "My-Jenkins-Server-SG"
  }
}
# -----------------------------------------------------------------------------
# 4 IAM Rolü ve Instance Profile Tanımı (EC2 için)
# -----------------------------------------------------------------------------

# EC2'nin AWS servisleriyle iletişim kurabilmesi için IAM Rolü (EKS_EC2_ROLE)
resource "aws_iam_role" "eks_ec2_role" {
  name = "EKS_EC2_ROLE"

  # EC2 servisinin bu rolü üstlenmesine izin veren güven ilişkisi politikası
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Action = "sts:AssumeRole",
        Effect = "Allow",
        Principal = {
          Service = "ec2.amazonaws.com"
        },
      },
    ],
  })

  tags = {
    Name = "EKS-EC2-Admin-Role"
  }
}

# Oluşturulan IAM Rolüne AdministratorAccess politikasını ekler
resource "aws_iam_role_policy_attachment" "eks_ec2_admin_attach" {
  role       = aws_iam_role.eks_ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess" # TALEP EDİLEN ERİŞİM
}

# IAM Rolünü EC2 instance'a atamak için Instance Profile oluşturma
resource "aws_iam_instance_profile" "eks_instance_profile" {
  name = "EKS-EC2-Instance-Profile"
  role = aws_iam_role.eks_ec2_role.name
}

# -----------------------------------------------------------------------------
# 5. AWS EC2 Spot Instance İsteği Tanımı (Jenkins Sunucusu)
# -----------------------------------------------------------------------------

resource "aws_spot_instance_request" "web_spot" {
  # Temel EC2 ayarları:
  ami                     = "ami-0a716d3f3b16d290c"
  instance_type           = "t3.xlarge"
  key_name                = aws_key_pair.jenkins_keypair.key_name

  vpc_security_group_ids  = [aws_security_group.My-Jenkins-Server-SG.id]
  subnet_id               = aws_subnet.jenkins_subnet_public_az1.id
  
  iam_instance_profile    = aws_iam_instance_profile.eks_instance_profile.name

  user_data               = templatefile("./02_install.sh", {}) # Jenkins kurulumu
  wait_for_fulfillment    = true
  
  # Kesintiye uğradığında ne yapılacağını belirtir. 
  # Bu, Spot isteği için en temel ve her zaman desteklenen üst düzey argümandır.
  instance_interruption_behavior = "stop" 

  root_block_device {
    volume_size             = 20
    delete_on_termination = true 
  }

  tags = {
    Name = "My-Jenkins-Server-SPOT"
  }
}

# -----------------------------------------------------------------------------
# 6. Elastic IP Tanımı ve EC2'ye Bağlantısı
# -----------------------------------------------------------------------------

# Elastic IP oluştur
resource "aws_eip" "jenkins_eip" {
  # 'true' yerine 'vpc' değeri kullanılmalıdır, çünkü EC2 bir VPC içindedir.
  domain = "vpc" 

  tags = {
    Name = "Jenkins-EIP"
  }
}

# Elastic IP'yi EC2 instance'a bağla
resource "aws_eip_association" "jenkins_eip_assoc" {
  instance_id   = aws_spot_instance_request.web_spot.id
  allocation_id = aws_eip.jenkins_eip.id
}

# -----------------------------------------------------------------------------
# 7. Çıktı (Elastic IP Adresi)
# -----------------------------------------------------------------------------

output "jenkins_public_ip" {
  description = "Elastic IP address of the Jenkins Server"
  value       = aws_eip.jenkins_eip.public_ip
}

# -----------------------------------------------------------------------------
# 8. EKS Servis Rolleri ve Node Group Rolü
# -----------------------------------------------------------------------------

# EKS Control Plane için IAM Servis Rolü
resource "aws_iam_role" "eks_master_role" {
  name = "EKS-Control-Plane-Role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Action = "sts:AssumeRole",
        Effect = "Allow",
        Principal = {
          Service = "eks.amazonaws.com"
        },
      },
    ],
  })
}

# EKS Control Plane için gerekli politikaları atama
resource "aws_iam_role_policy_attachment" "eks_master_policy" {
  role       = aws_iam_role.eks_master_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}
resource "aws_iam_role_policy_attachment" "eks_master_vpc_policy" {
  role       = aws_iam_role.eks_master_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController"
}

# EKS Worker Node'ları için IAM Rolü
resource "aws_iam_role" "eks_node_role" {
  name = "EKS-Worker-Node-Role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Action = "sts:AssumeRole",
        Effect = "Allow",
        Principal = {
          Service = "ec2.amazonaws.com"
        },
      },
    ],
  })
}

# Worker Node'ları için gerekli politikaları atama
resource "aws_iam_role_policy_attachment" "eks_node_policy_1" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}
resource "aws_iam_role_policy_attachment" "eks_node_policy_2" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}
resource "aws_iam_role_policy_attachment" "eks_node_policy_3" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# -----------------------------------------------------------------------------
# 9. EKS Kümesi ve Node Group Tanımı
# -----------------------------------------------------------------------------

resource "aws_eks_cluster" "eks_cluster" {
  name     = "Jenkins-Managed-EKS-Cluster"
  role_arn = aws_iam_role.eks_master_role.arn

  # EKS'nin VPC ağ yapılandırması
  vpc_config {
    subnet_ids = [
      aws_subnet.jenkins_subnet_public_az1.id,
      aws_subnet.jenkins_subnet_public_az2.id, # İkinci subnet eklendi
    ]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_master_policy,
    aws_iam_role_policy_attachment.eks_master_vpc_policy,
  ]
}

# EKS Node Group (Worker Düğümleri) Tanımı
resource "aws_eks_node_group" "eks_node_group" {
  cluster_name    = aws_eks_cluster.eks_cluster.name
  node_group_name = "default-node-group"
    subnet_ids      = [
    aws_subnet.jenkins_subnet_public_az1.id,
    aws_subnet.jenkins_subnet_public_az2.id, # İkinci subnet eklendi
  ] # Worker'ları da aynı public subnet'e koyar
  node_role_arn   = aws_iam_role.eks_node_role.arn

    # ----------------------------------------------------------------------
    #SPOT KAPASİTESİ İÇİN EK KOD
    # ----------------------------------------------------------------------
  
  # Kapasite tipini SPOT olarak ayarlar.
  capacity_type = "SPOT"
  
  # Spot kesintisine karşı dayanıklılığı artırmak için birden fazla, benzer 
  # instance tipi belirtmek en iyi uygulamadır (AWS, en uygun fiyat/kapasite
  # dengesini bulmak için bu tipleri dener).
  instance_types = ["t3.medium", "t3.large", "t2.medium", "t2.large"] 
  disk_size      = 20

  # Node sayısı ayarı
  scaling_config {
    desired_size = 2
    max_size     = 3
    min_size     = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_node_policy_1,
    aws_iam_role_policy_attachment.eks_node_policy_2,
    aws_iam_role_policy_attachment.eks_node_policy_3,
  ]
}

# -----------------------------------------------------------------------------
# 10. EKS Çıktıları
# -----------------------------------------------------------------------------

output "eks_cluster_endpoint" {
  description = "EKS Cluster API Endpoint"
  value       = aws_eks_cluster.eks_cluster.endpoint
}