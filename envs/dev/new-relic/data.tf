# The cluster is created by envs/dev/eks, so it's looked up by name here
data "aws_eks_cluster" "eks" {
  name = "${var.env}-${var.eks_cluster_name}"
}

data "aws_eks_cluster_auth" "eks" {
  name = data.aws_eks_cluster.eks.name
}
