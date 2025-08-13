# OpenShift Deployment Guide

## Table of Contents
1. [Prerequisites](#prerequisites)
2. [Quick Start](#quick-start)
3. [Production Deployment](#production-deployment)
4. [Configuration](#configuration)
5. [Monitoring](#monitoring)
6. [Troubleshooting](#troubleshooting)
7. [Maintenance](#maintenance)

## Prerequisites

### OpenShift Cluster Requirements
- OpenShift Container Platform 4.10+ 
- OpenShift Container Storage (OCS) configured
- 3+ control plane nodes (HA)
- 3+ worker nodes (minimum 8 vCPU, 32GB RAM each)
- 2TB+ storage for OCS persistent volumes

### Required Operators
```bash
# Install required operators from OperatorHub
oc apply -f - <<EOF
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: openshift-pipelines-operator
  namespace: openshift-operators
spec:
  channel: stable
  name: openshift-pipelines-operator-rh
  source: redhat-operators
  sourceNamespace: openshift-marketplace
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: openshift-gitops-operator
  namespace: openshift-operators
spec:
  channel: stable
  name: openshift-gitops-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
EOF
```

### CLI Tools Installation
```bash
# Install OpenShift CLI (oc)
wget https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/openshift-client-linux.tar.gz
tar xvf openshift-client-linux.tar.gz
sudo mv oc kubectl /usr/local/bin/

# Install Tekton CLI (tkn)
wget https://github.com/tektoncd/cli/releases/download/v0.32.0/tkn_0.32.0_Linux_x86_64.tar.gz
tar xvf tkn_0.32.0_Linux_x86_64.tar.gz
sudo mv tkn /usr/local/bin/

# Install Helm
curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# Install ArgoCD CLI
curl -sSL -o /usr/local/bin/argocd https://github.com/argoproj/argo-cd/releases/latest/download/argocd-linux-amd64
chmod +x /usr/local/bin/argocd
```

## Quick Start

### 1. Clone Repository
```bash
git clone https://github.com/your-org/vuln-scanner-platform.git
cd vuln-scanner-platform
```

### 2. Login to OpenShift
```bash
# Login with token
oc login --token=<your-token> --server=https://api.cluster.example.com:6443

# Or login with username/password
oc login -u <username> -p <password> https://api.cluster.example.com:6443
```

### 3. Run Automated Deployment
```bash
# Make deployment script executable
chmod +x scripts/deploy-openshift.sh

# Run deployment with parameters
./scripts/deploy-openshift.sh \
  --cluster https://api.cluster.example.com:6443 \
  --token <your-token> \
  --domain apps.example.com \
  --snyk-token <snyk-broker-token> \
  --defectdojo-pass <admin-password>
```

## Production Deployment

### 1. Create Projects (Namespaces)
```bash
# Create all required projects
oc new-project vuln-scanning \
  --display-name="Vulnerability Scanning" \
  --description="Main scanning components"

oc new-project vuln-defectdojo \
  --display-name="DefectDojo" \
  --description="Vulnerability management platform"

oc new-project vuln-monitoring \
  --display-name="Monitoring" \
  --description="Monitoring and observability"

oc new-project vuln-scanner-jobs \
  --display-name="Scanner Jobs" \
  --description="Scanner job execution"
```

### 2. Apply Security Context Constraints
```bash
# Apply custom SCCs
oc apply -f openshift/scc-scanner.yaml

# Add SCCs to service accounts
oc adm policy add-scc-to-user vuln-scanner-scc \
  -z scan-orchestrator -n vuln-scanning

oc adm policy add-scc-to-user snyk-broker-scc \
  -z snyk-broker-sa -n vuln-scanning

oc adm policy add-scc-to-user defectdojo-scc \
  -z default -n vuln-defectdojo
```

### 3. Create ImageStreams and BuildConfigs
```bash
# Create ImageStreams
oc apply -f openshift/imagestreams.yaml

# Create BuildConfigs for custom images
oc apply -f openshift/buildconfigs.yaml

# Start builds
oc start-build scan-orchestrator -n vuln-scanning --follow
oc start-build trivy-scanner -n vuln-scanning --follow
oc start-build grype-scanner -n vuln-scanning --follow
```

### 4. Deploy Core Components
```bash
# Apply DeploymentConfigs
oc apply -f openshift/deploymentconfigs.yaml

# Create Routes for external access
oc apply -f openshift/routes.yaml

# Apply ConfigMaps and Secrets
oc create secret generic snyk-broker-token \
  --from-literal=token=$SNYK_BROKER_TOKEN \
  -n vuln-scanning

oc create secret generic postgresql-secret \
  --from-literal=username=scanuser \
  --from-literal=password=$(openssl rand -base64 32) \
  -n vuln-scanning

oc create secret generic redis-secret \
  --from-literal=password=$(openssl rand -base64 32) \
  -n vuln-scanning
```

### 5. Deploy Using OpenShift Template
```bash
# Process and apply template
oc process -f openshift/openshift-template.yaml \
  -p PROJECT_NAME=vuln-scanning \
  -p ROUTE_HOST=scanner-api.apps.example.com \
  -p SNYK_BROKER_TOKEN=$SNYK_BROKER_TOKEN \
  -p POSTGRES_PASSWORD=$(openssl rand -base64 32) \
  -p REDIS_PASSWORD=$(openssl rand -base64 32) \
  -p DEFECTDOJO_ADMIN_PASSWORD=$DD_ADMIN_PASS | oc apply -f -
```

### 6. Setup Tekton Pipelines
```bash
# Create pipeline and tasks
oc apply -f openshift/pipelines/scanner-pipeline.yaml
oc apply -f openshift/pipelines/tasks/

# Create triggers and event listeners
oc apply -f openshift/pipelines/triggers.yaml

# Get webhook URL
oc get route el-scanner-webhook-listener -n vuln-scanning \
  -o jsonpath='https://{.spec.host}'
```

### 7. Configure GitOps with ArgoCD
```bash
# Apply ArgoCD application
oc apply -f openshift/gitops/argocd-application.yaml

# Check sync status
argocd app get vulnerability-scanner-platform

# Sync application
argocd app sync vulnerability-scanner-platform
```

## Configuration

### Scanner Configuration
```bash
# Edit scanner configurations
oc edit configmap orchestrator-config -n vuln-scanning

# Update scanner-specific settings
oc edit configmap trivy-config -n vuln-scanning
oc edit configmap grype-config -n vuln-scanning
oc edit configmap snyk-broker-config -n vuln-scanning
```

### Resource Limits and Quotas
```yaml
# Apply resource quotas
oc apply -f - <<EOF
apiVersion: v1
kind: ResourceQuota
metadata:
  name: scanner-quota
  namespace: vuln-scanner-jobs
spec:
  hard:
    requests.cpu: "100"
    requests.memory: 200Gi
    limits.cpu: "200"
    limits.memory: 400Gi
    persistentvolumeclaims: "50"
    openshift.io/imagestreams: "20"
EOF
```

### Network Policies
```bash
# Apply network policies for security
oc apply -f openshift/network-policies.yaml

# Allow specific namespaces
oc label namespace vuln-monitoring \
  network.openshift.io/policy-group=monitoring
```

### Storage Configuration
```bash
# Create PVCs for databases
oc apply -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgresql-pvc
  namespace: vuln-scanning
spec:
  accessModes:
  - ReadWriteOnce
  resources:
    requests:
      storage: 100Gi
  storageClassName: ocs-storagecluster-ceph-rbd
EOF
```

## Monitoring

### Enable OpenShift Monitoring
```bash
# Create ServiceMonitor for metrics collection
oc apply -f - <<EOF
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: scan-orchestrator
  namespace: vuln-scanning
spec:
  selector:
    matchLabels:
      app: scan-orchestrator
  endpoints:
  - port: metrics
    interval: 30s
    path: /metrics
EOF
```

### Access Monitoring Dashboards
```bash
# Get Grafana route
oc get route grafana-scanner -n vuln-monitoring

# Get Prometheus route
oc get route prometheus-scanner -n vuln-monitoring

# Access OpenShift Console monitoring
echo "https://console-openshift-console.apps.example.com/monitoring"
```

## Troubleshooting

### Common Issues

#### Pods Not Starting
```bash
# Check pod status
oc get pods -n vuln-scanning

# Describe pod for events
oc describe pod <pod-name> -n vuln-scanning

# Check SCC assignment
oc get pod <pod-name> -n vuln-scanning -o yaml | grep scc

# View pod logs
oc logs -f <pod-name> -n vuln-scanning
```

#### ImageStream Issues
```bash
# Check ImageStream status
oc get is -n vuln-scanning

# Check build status
oc get builds -n vuln-scanning

# View build logs
oc logs -f bc/scan-orchestrator -n vuln-scanning
```

#### Pipeline Failures
```bash
# List pipeline runs
tkn pipelinerun list -n vuln-scanning

# Check pipeline run logs
tkn pipelinerun logs <pipelinerun-name> -n vuln-scanning

# Debug failed task
tkn taskrun logs <taskrun-name> -n vuln-scanning
```

#### Route Not Accessible
```bash
# Check route status
oc get routes -n vuln-scanning

# Verify route admits traffic
oc describe route scan-orchestrator -n vuln-scanning

# Test route connectivity
curl -k https://scanner-api.apps.example.com/health
```

### Debug Commands
```bash
# Enter pod shell
oc rsh <pod-name> -n vuln-scanning

# Port forward for local debugging
oc port-forward <pod-name> 8080:8080 -n vuln-scanning

# View events
oc get events -n vuln-scanning --sort-by='.lastTimestamp'

# Check resource usage
oc adm top pods -n vuln-scanning
```

## Maintenance

### Backup Procedures
```bash
# Backup using Velero
velero backup create vuln-scanner-backup \
  --include-namespaces vuln-scanning,vuln-defectdojo,vuln-monitoring

# Backup configurations
oc get all,configmap,secret,pvc \
  -n vuln-scanning \
  -o yaml > backup-scanning-$(date +%Y%m%d).yaml
```

### Update Procedures
```bash
# Update images using BuildConfig
oc start-build scan-orchestrator -n vuln-scanning

# Rolling update for DeploymentConfig
oc rollout latest dc/scan-orchestrator -n vuln-scanning

# Monitor rollout status
oc rollout status dc/scan-orchestrator -n vuln-scanning
```

### Scaling Operations
```bash
# Manual scaling
oc scale dc/scan-orchestrator --replicas=3 -n vuln-scanning

# Configure HPA
oc autoscale dc/scan-orchestrator \
  --min=2 --max=10 --cpu-percent=70 \
  -n vuln-scanning
```

### Certificate Management
```bash
# Create TLS secret for routes
oc create secret tls scanner-tls \
  --cert=tls.crt \
  --key=tls.key \
  -n vuln-scanning

# Update route with custom certificate
oc patch route scan-orchestrator \
  -p '{"spec":{"tls":{"certificate":"$(cat tls.crt)","key":"$(cat tls.key)"}}}' \
  -n vuln-scanning
```

### Log Management
```bash
# Configure log forwarding
oc apply -f - <<EOF
apiVersion: logging.openshift.io/v1
kind: ClusterLogForwarder
metadata:
  name: instance
  namespace: openshift-logging
spec:
  outputs:
  - name: scanner-logs
    type: elasticsearch
    url: https://elasticsearch.logging.svc:9200
  pipelines:
  - name: scanner-pipeline
    inputRefs:
    - application
    outputRefs:
    - scanner-logs
    labels:
      component: vulnerability-scanner
EOF
```

## Support

For additional help:
- Check the [README](../README.md) for architecture details
- Review [OpenShift documentation](https://docs.openshift.com)
- Open an issue on [GitHub](https://github.com/your-org/vuln-scanner-platform/issues)
- Contact the security team at security@your-org.com