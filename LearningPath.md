# Learning Path

This is the general plan to get up to speed on Kubernetes deployed in AWS using Terraform or CDK, and possibly creating a Go wrapper that can read manifest files and update our environment.

1. Get up to speed on Kubernetes basics. Learn architecture and how to handle nodes, pods, storage, configmaps, secrets.
2. Review terraform.  My knowledge is out of date so I'll need to relearn how state files are managed and HCL2 syntax.
3. Begin creating EKS clusters.  Probably use [terraform-aws-modules/eks/aws](https://registry.terraform.io/modules/terraform-aws-modules/eks/aws/latest) module
4. Investigate management practices.  Use of helm charts, build wrapper with Golang


##Considerations
- Kind used in cicd pipeline for testing?
- argocd or some other manager?
- CDK vs terraform
- Use k9s instead of kubectl commands
- Use netshoot?
- Service mesh
