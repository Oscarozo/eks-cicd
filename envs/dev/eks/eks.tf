resource "aws_iam_role" "eks" {
  name = "${var.env}-${var.eks_cluster_name}-eks-cluster"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "sts:AssumeRole"
        Principal = {
          Service = "eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "eks" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks.name
}

resource "aws_eks_cluster" "eks" {
  name     = "${var.env}-${var.eks_cluster_name}"
  version  = var.eks_version
  role_arn = aws_iam_role.eks.arn

  vpc_config {
    # Nodes and pods reach the API privately inside the VPC; the public endpoint
    # is only open to the admin IP (kubectl / terraform helm provider).
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = ["181.121.51.178/32"]

    subnet_ids = data.terraform_remote_state.vpc.outputs.private_subnet_ids
  }

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }

  depends_on = [aws_iam_role_policy_attachment.eks]
}
