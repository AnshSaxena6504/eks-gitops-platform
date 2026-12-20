resource "aws_iam_user" "jenkins" {
  name = "jenkins-ecr-push"
}

data "aws_iam_policy_document" "ecr_push" {
  statement {
    sid       = "GetAuthToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushPullGitopsDemo"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [aws_ecr_repository.app.arn]
  }
}

resource "aws_iam_user_policy" "jenkins_ecr_push" {
  name   = "ecr-push-gitops-demo"
  user   = aws_iam_user.jenkins.name
  policy = data.aws_iam_policy_document.ecr_push.json
}
