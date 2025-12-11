####### Variables #######
variable "ami_id" {
  description = "ID de la AMI para la instancia EC2"
  # AMI Amazon Linux 2 en us-east-1
  default     = "ami-0440d3b780d96b29d"
}

variable "instance_type" {
  description = "Tipo de instancia EC2"
  # t2.micro está en el Free Tier y soportado en todas las AZ
  default     = "t3.micro"
}

variable "server_name" {
  description = "Nombre del servidor web"
  default     = "nginx-server"
}

variable "environment" {
  description = "Ambiente de la aplicación"
  default     = "test"
}

####### Provider #######
provider "aws" {
  region = "us-east-1"
}

####### Datos de VPC / Subnets (usamos la VPC por defecto) #######
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

####### Key Pair (usamos la llave ya incluida en el repo) #######
resource "aws_key_pair" "nginx-server-ssh" {
  key_name   = "nginx-server-ssh"
  public_key = file("${var.server_name}.key.pub")

  tags = {
    Name        = var.server_name
    Environment = var.environment
    Owner       = "cldiazl@uce.edu.ec"
    Team        = "DevOps"
    Project     = "UCE"
  }
}

####### Security Group para las instancias (HTTP y SSH) #######
resource "aws_security_group" "nginx-server-sg" {
  name        = "nginx-server-sg"
  description = "Security group allowing SSH and HTTP access"
  vpc_id      = data.aws_vpc.default.id

  # SSH (solo laboratorio; en producción limitar IP)
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # HTTP
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = var.server_name
    Environment = var.environment
    Owner       = "juan-guevara@uce.edu.ec"
    Team        = "DevOps"
    Project     = "UCE"
  }
}

####### Launch Template (modelo de EC2 con Nginx + Poke-API) #######
resource "aws_launch_template" "nginx_lt" {
  name_prefix   = "nginx-lt-"
  image_id      = var.ami_id
  instance_type = var.instance_type
  key_name      = aws_key_pair.nginx-server-ssh.key_name

  vpc_security_group_ids = [aws_security_group.nginx-server-sg.id]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    # Actualizar paquetes
    yum update -y

    # Instalar nginx y git
    yum install -y nginx git

    systemctl enable nginx
    systemctl start nginx

    # Limpiar el contenido por defecto de nginx
    rm -rf /usr/share/nginx/html/*

    # Clonar tu repo Poke-API
    cd /tmp
    git clone https://github.com/ChrisD14/Poke-API.git
    cd Poke-API

    # Copiar los archivos al directorio web
    cp poke.html /usr/share/nginx/html/index.html
    cp detalle.html /usr/share/nginx/html/
    cp pen.js /usr/share/nginx/html/
    cp style.css /usr/share/nginx/html/

    # Ajustar permisos (por si acaso)
    chown -R nginx:nginx /usr/share/nginx/html
  EOF
  )

  tag_specifications {
    resource_type = "instance"

    tags = {
      Name        = var.server_name
      Environment = var.environment
      Owner       = "juan-guevara@uce.edu.ec"
      Team        = "DevOps"
      Project     = "UCE"
    }
  }
}

####### Application Load Balancer #######
resource "aws_lb" "nginx_alb" {
  name               = "nginx-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.nginx-server-sg.id]
  subnets            = data.aws_subnets.default.ids

  tags = {
    Name        = "nginx-alb"
    Environment = var.environment
  }
}

####### Target Group para las instancias del ASG #######
resource "aws_lb_target_group" "nginx_tg" {
  name     = "nginx-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = data.aws_vpc.default.id

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    unhealthy_threshold = 2
    healthy_threshold   = 3
  }

  tags = {
    Name        = "nginx-tg"
    Environment = var.environment
  }
}

####### Listener del ALB (HTTP 80) #######
resource "aws_lb_listener" "nginx_listener" {
  load_balancer_arn = aws_lb.nginx_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.nginx_tg.arn
  }
}

####### Auto Scaling Group (4–6 instancias) #######
resource "aws_autoscaling_group" "nginx_asg" {
  name                      = "nginx-asg"
  min_size                  = 4
  max_size                  = 6
  desired_capacity          = 4
  health_check_type         = "EC2"
  health_check_grace_period = 60

  vpc_zone_identifier = data.aws_subnets.default.ids

  target_group_arns = [aws_lb_target_group.nginx_tg.arn]

  launch_template {
    id      = aws_launch_template.nginx_lt.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = var.server_name
    propagate_at_launch = true
  }
}

####### Outputs #######

# DNS público del Load Balancer
output "alb_dns_name" {
  description = "DNS público del Application Load Balancer"
  value       = aws_lb.nginx_alb.dns_name
}

# Tamaño actual del ASG (para ver cuántas instancias hay)
output "asg_desired_capacity" {
  description = "Capacidad deseada del Auto Scaling Group"
  value       = aws_autoscaling_group.nginx_asg.desired_capacity
}
