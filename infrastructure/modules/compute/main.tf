data "aws_region" "current" {}

# x86 (t3) and ARM (t4g) both work: the AMI follows the instance type.
data "aws_ec2_instance_type" "this" {
  instance_type = var.instance_type
}

locals {
  arch = contains(data.aws_ec2_instance_type.this.supported_architectures, "arm64") ? "arm64" : "x86_64"
}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${local.arch}"
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.name}/app"
  retention_in_days = var.log_retention_days
}

resource "aws_instance" "app" {
  ami                    = data.aws_ssm_parameter.ami.insecure_value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [var.security_group_id]
  iam_instance_profile   = aws_iam_instance_profile.app.name
  tags                   = { Name = var.name }

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    deploy_script = file("${path.module}/deploy_app.sh")
    app_image     = var.app_image
    app_port      = var.app_port
    environment   = var.environment
    log_level     = var.log_level
    log_group     = aws_cloudwatch_log_group.app.name
    region        = data.aws_region.current.region
  })

  # IMDSv2 only. With a hop limit of 1, containers cannot reach the instance role.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_gb
    encrypted   = true
  }

  # The pipeline owns the app version after the first boot, so a new AMI or a new
  # app_image must not touch a running server. Rebuild it on purpose with:
  # terraform apply -replace=module.compute.aws_instance.app
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  # The instance pulls and logs at first boot, so its permissions must exist.
  depends_on = [aws_iam_role_policy.app]
}

# The only command the pipeline may run on the server: deploy one image.
resource "aws_ssm_document" "deploy" {
  name            = "${var.name}-deploy"
  document_type   = "Command"
  document_format = "YAML"

  content = yamlencode({
    schemaVersion = "2.2"
    description   = "Deploy an app image and roll back if it is unhealthy"
    parameters = {
      Image = {
        type           = "String"
        description    = "Full image name with tag"
        allowedPattern = "^[a-z0-9][a-z0-9./_-]*:[A-Za-z0-9._-]+$"
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "300"
        runCommand     = ["/usr/local/bin/deploy_app.sh '{{ Image }}'"]
      }
    }]
  })
}
