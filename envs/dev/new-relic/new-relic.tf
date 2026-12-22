# Sends cluster metrics, Kubernetes events and pod logs to New Relic.
# Kept apart from envs/dev/eks because the agents can't start until the license key Secret exists, and that Secret
# can only be created once the cluster is up. Apply this folder after creating the Secret (see README.md).
# The license key isn't here, so it never reaches the Terraform state.
resource "helm_release" "newrelic" {
  name = "newrelic-bundle"

  repository       = "https://helm-charts.newrelic.com"
  chart            = "nri-bundle"
  namespace        = "newrelic"
  create_namespace = true
  version          = "9.0.5"

  values = [file("values/new-relic.yml")]

  set = [{
    name  = "global.cluster"
    value = data.aws_eks_cluster.eks.name
  }]
}
