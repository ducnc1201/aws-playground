resource "aws_ecr_repository" "app" {
  name                 = "${var.project}-app"
  image_tag_mutability = "IMMUTABLE" # tags are git SHAs, never overwritten
  force_delete         = true        # lab: allow destroy even if images remain

  image_scanning_configuration {
    scan_on_push = true
  }
}

# Storage is ~$0.10/GB-month, so keep only the latest few images.
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 5 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 5
      }
      action = { type = "expire" }
    }]
  })
}
