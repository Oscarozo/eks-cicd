# Sends cluster metrics, Kubernetes events and pod logs to New Relic.
# The license key isn't here, so it never reaches the Terraform state. Create its Secret by hand first (see README.md).
resource "helm_release" "newrelic" {
  name = "newrelic-bundle"

  repository = "https://helm-charts.newrelic.com"
  chart      = "nri-bundle"
  namespace  = "newrelic"
  version    = "9.0.5"

  values = [file("values/new-relic.yml")]

  set = [{
    name  = "global.cluster"
    value = aws_eks_cluster.eks.name
  }]

  depends_on = [aws_eks_node_group.general]
}
