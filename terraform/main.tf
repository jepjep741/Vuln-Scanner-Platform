# Terraform Infrastructure for OpenShift Vulnerability Scanner Platform

terraform {
  required_version = ">= 1.0"
  
  required_providers {
    openshift = {
      source  = "llomgui/openshift"
      version = "~> 1.2"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.23"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.11"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.4"
    }
  }
  
  backend "s3" {
    bucket = "terraform-state-openshift-vuln-scanner"
    key    = "openshift/terraform.tfstate"
    region = "us-east-1"
    encrypt = true
    dynamodb_table = "terraform-state-lock"
  }
}

# Provider configurations
provider "kubernetes" {
  config_path = var.kubeconfig_path
}

provider "openshift" {
  config_path = var.kubeconfig_path
}

provider "helm" {
  kubernetes {
    config_path = var.kubeconfig_path
  }
}

# Variables
variable "kubeconfig_path" {
  description = "Path to OpenShift kubeconfig file"
  type        = string
  default     = "~/.kube/config"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "production"
}

variable "openshift_cluster_domain" {
  description = "OpenShift cluster domain"
  type        = string
  default     = "apps.example.com"
}

variable "internal_registry_url" {
  description = "OpenShift internal registry URL"
  type        = string
  default     = "image-registry.openshift-image-registry.svc:5000"
}

variable "snyk_broker_token" {
  description = "Snyk broker token"
  type        = string
  sensitive   = true
}

variable "defectdojo_admin_password" {
  description = "DefectDojo admin password"
  type        = string
  sensitive   = true
}

# OpenShift Projects (Namespaces)
resource "kubernetes_namespace" "vuln_scanning" {
  metadata {
    name = "vuln-scanning"
    labels = {
      name        = "vuln-scanning"
      environment = var.environment
      managed-by  = "terraform"
      "openshift.io/cluster-monitoring" = "true"
    }
    annotations = {
      "openshift.io/display-name" = "Vulnerability Scanning"
      "openshift.io/description"  = "Container vulnerability scanning platform"
    }
  }
}

resource "kubernetes_namespace" "defectdojo" {
  metadata {
    name = "vuln-defectdojo"
    labels = {
      name        = "vuln-defectdojo"
      environment = var.environment
      managed-by  = "terraform"
    }
    annotations = {
      "openshift.io/display-name" = "DefectDojo"
      "openshift.io/description"  = "Vulnerability management platform"
    }
  }
}

resource "kubernetes_namespace" "monitoring" {
  metadata {
    name = "vuln-monitoring"
    labels = {
      name        = "vuln-monitoring"
      environment = var.environment
      managed-by  = "terraform"
      "openshift.io/cluster-monitoring" = "true"
    }
  }
}

resource "kubernetes_namespace" "scanner_jobs" {
  metadata {
    name = "vuln-scanner-jobs"
    labels = {
      name        = "vuln-scanner-jobs"
      environment = var.environment
      purpose     = "batch-scanning"
      managed-by  = "terraform"
    }
    annotations = {
      "openshift.io/display-name" = "Scanner Jobs"
      "openshift.io/description"  = "Namespace for scanner job execution"
    }
  }
}

# OpenShift Resource Quotas
resource "kubernetes_resource_quota" "scanner_jobs_quota" {
  metadata {
    name      = "scanner-jobs-quota"
    namespace = kubernetes_namespace.scanner_jobs.metadata[0].name
  }
  
  spec {
    hard = {
      "requests.cpu"    = "100"
      "requests.memory" = "200Gi"
      "limits.cpu"      = "200"
      "limits.memory"   = "400Gi"
      "persistentvolumeclaims" = "50"
      "openshift.io/imagestreams" = "20"
    }
  }
}

# OpenShift Limit Ranges
resource "kubernetes_limit_range" "scanner_limits" {
  metadata {
    name      = "scanner-limits"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  spec {
    limit {
      type = "Container"
      default = {
        cpu    = "2"
        memory = "2Gi"
      }
      default_request = {
        cpu    = "500m"
        memory = "512Mi"
      }
      max = {
        cpu    = "4"
        memory = "8Gi"
      }
      min = {
        cpu    = "100m"
        memory = "128Mi"
      }
    }
    
    limit {
      type = "PersistentVolumeClaim"
      min = {
        storage = "1Gi"
      }
      max = {
        storage = "500Gi"
      }
    }
  }
}

# Secrets
resource "kubernetes_secret" "snyk_broker" {
  metadata {
    name      = "snyk-broker-token"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  data = {
    token = var.snyk_broker_token
  }
  
  type = "Opaque"
}

resource "kubernetes_secret" "postgres" {
  metadata {
    name      = "postgresql-secret"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  data = {
    username = base64encode("scanuser")
    password = base64encode(random_password.postgres_password.result)
  }
  
  type = "Opaque"
}

resource "random_password" "postgres_password" {
  length  = 32
  special = true
}

resource "kubernetes_secret" "redis" {
  metadata {
    name      = "redis-secret"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  data = {
    password = base64encode(random_password.redis_password.result)
  }
  
  type = "Opaque"
}

resource "random_password" "redis_password" {
  length  = 32
  special = true
}

# ConfigMaps
resource "kubernetes_config_map" "orchestrator_config" {
  metadata {
    name      = "orchestrator-config"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  data = {
    "config.yaml" = templatefile("${path.module}/configs/orchestrator-openshift.yaml", {
      postgres_host = "postgresql.${kubernetes_namespace.vuln_scanning.metadata[0].name}.svc.cluster.local"
      redis_host    = "redis.${kubernetes_namespace.vuln_scanning.metadata[0].name}.svc.cluster.local"
      registry_url  = var.internal_registry_url
    })
  }
}

# Network Policies for OpenShift
resource "kubernetes_network_policy" "vuln_scanning_ingress" {
  metadata {
    name      = "vuln-scanning-network-policy"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  spec {
    pod_selector {}
    
    policy_types = ["Ingress", "Egress"]
    
    ingress {
      from {
        namespace_selector {
          match_labels = {
            name = kubernetes_namespace.vuln_scanning.metadata[0].name
          }
        }
      }
    }
    
    ingress {
      from {
        namespace_selector {
          match_labels = {
            name = kubernetes_namespace.scanner_jobs.metadata[0].name
          }
        }
      }
    }
    
    # Allow OpenShift ingress
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "network.openshift.io/policy-group" = "ingress"
          }
        }
      }
    }
    
    # Allow OpenShift monitoring
    ingress {
      from {
        namespace_selector {
          match_labels = {
            name = "openshift-monitoring"
          }
        }
      }
    }
    
    egress {
      to {
        namespace_selector {}
      }
    }
    
    egress {
      ports {
        port     = "443"
        protocol = "TCP"
      }
      ports {
        port     = "80"
        protocol = "TCP"
      }
      to {
        ip_block {
          cidr = "0.0.0.0/0"
        }
      }
    }
  }
}

# Service Accounts and RBAC
resource "kubernetes_service_account" "scan_orchestrator" {
  metadata {
    name      = "scan-orchestrator"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
}

resource "kubernetes_role" "scanner_role" {
  metadata {
    name      = "scanner-role"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  rule {
    api_groups = [""]
    resources  = ["pods", "services"]
    verbs      = ["get", "list", "watch"]
  }
  
  rule {
    api_groups = ["batch"]
    resources  = ["jobs"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete"]
  }
  
  rule {
    api_groups = ["apps.openshift.io"]
    resources  = ["deploymentconfigs"]
    verbs      = ["get", "list", "watch"]
  }
  
  rule {
    api_groups = ["image.openshift.io"]
    resources  = ["imagestreams", "imagestreamtags"]
    verbs      = ["get", "list", "watch"]
  }
}

resource "kubernetes_role_binding" "scanner_binding" {
  metadata {
    name      = "scanner-binding"
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
  
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role.scanner_role.metadata[0].name
  }
  
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account.scan_orchestrator.metadata[0].name
    namespace = kubernetes_namespace.vuln_scanning.metadata[0].name
  }
}

# Helm Releases for OpenShift
resource "helm_release" "vuln_scanner" {
  name       = "vuln-scanner"
  namespace  = kubernetes_namespace.vuln_scanning.metadata[0].name
  chart      = "../helm/vuln-scanner"
  
  values = [
    templatefile("${path.module}/helm-values/openshift-${var.environment}.yaml", {
      cluster_domain = var.openshift_cluster_domain
      registry_url   = var.internal_registry_url
    })
  ]
  
  set_sensitive {
    name  = "snyk.broker.token"
    value = var.snyk_broker_token
  }
  
  set {
    name  = "global.openshift"
    value = "true"
  }
  
  set {
    name  = "global.registry"
    value = var.internal_registry_url
  }
  
  depends_on = [
    kubernetes_namespace.vuln_scanning,
    kubernetes_secret.snyk_broker,
    kubernetes_secret.postgres,
    kubernetes_secret.redis,
    kubernetes_service_account.scan_orchestrator
  ]
}

# Outputs
output "projects" {
  value = {
    scanning   = kubernetes_namespace.vuln_scanning.metadata[0].name
    defectdojo = kubernetes_namespace.defectdojo.metadata[0].name
    monitoring = kubernetes_namespace.monitoring.metadata[0].name
    jobs       = kubernetes_namespace.scanner_jobs.metadata[0].name
  }
}

output "routes" {
  value = {
    scanner_api = "https://scanner-api.${var.openshift_cluster_domain}"
    defectdojo  = "https://defectdojo.${var.openshift_cluster_domain}"
    grafana     = "https://grafana-scanner.${var.openshift_cluster_domain}"
    prometheus  = "https://prometheus-scanner.${var.openshift_cluster_domain}"
  }
}

output "internal_endpoints" {
  value = {
    orchestrator = "http://scan-orchestrator-service.${kubernetes_namespace.vuln_scanning.metadata[0].name}.svc.cluster.local:8080"
    defectdojo   = "http://defectdojo.${kubernetes_namespace.defectdojo.metadata[0].name}.svc.cluster.local:8080"
    redis        = "redis.${kubernetes_namespace.vuln_scanning.metadata[0].name}.svc.cluster.local:6379"
    postgresql   = "postgresql.${kubernetes_namespace.vuln_scanning.metadata[0].name}.svc.cluster.local:5432"
  }
}

output "registry" {
  value = {
    internal = var.internal_registry_url
    projects = {
      scanning = "${var.internal_registry_url}/${kubernetes_namespace.vuln_scanning.metadata[0].name}"
      jobs     = "${var.internal_registry_url}/${kubernetes_namespace.scanner_jobs.metadata[0].name}"
    }
  }
}