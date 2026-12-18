# Provides the CPU and memory metrics that HPAs (and `kubectl top`) read.
resource "aws_eks_addon" "metrics_server" {
  cluster_name  = aws_eks_cluster.eks.name
  addon_name    = "metrics-server"
  addon_version = "v0.9.1-eksbuild.4"

  depends_on = [aws_eks_node_group.general]
}
