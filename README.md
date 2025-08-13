# OpenShift Container Vulnerability Scanning Platform with DefectDojo Integration

## Executive Summary

This solution provides a comprehensive vulnerability scanning platform built specifically for Red Hat OpenShift Container Platform. It integrates multiple security scanners (Trivy, Grype, Snyk via Broker, Clair, and Nuclei) with DefectDojo for centralized vulnerability management and reporting. The architecture leverages OpenShift-native features including DeploymentConfigs, BuildConfigs, Routes, ImageStreams, and Tekton Pipelines for a fully integrated container security solution.

## Platform Architecture

### OpenShift-Native Design

The platform is designed to run natively on OpenShift 4.x, utilizing:
- **OpenShift Projects** for namespace isolation
- **DeploymentConfigs** for application deployment
- **BuildConfigs** with S2I (Source-to-Image) for custom scanner images
- **ImageStreams** for image management
- **Routes** for external access with edge TLS termination
- **SecurityContextConstraints (SCC)** for security policies
- **OpenShift Pipelines (Tekton)** for CI/CD automation
- **OpenShift GitOps (ArgoCD)** for declarative configuration management

### Core Components

#### 1. **Scan Orchestrator**
- **Deployment**: OpenShift DeploymentConfig with HPA (Horizontal Pod Autoscaler)
- **Purpose**: Central management system for coordinating vulnerability scans
- **Responsibilities**:
  - Job scheduling and queue management via OpenShift Jobs
  - Scanner lifecycle management using OpenShift APIs
  - Result aggregation and normalization
  - DefectDojo API integration
- **Technology Stack**: Go-based service with Redis for job queuing
- **OpenShift Features**: 
  - ServiceAccount with RBAC for cluster operations
  - ConfigMaps for configuration management
  - Secrets for sensitive data

#### 2. **Security Scanners**

##### Trivy (Aqua Security) - On-Premise
- **Deployment**: Custom BuildConfig with S2I, deployed as OpenShift Job
- **ImageStream**: `trivy-scanner:custom` in internal registry
- **Capabilities**: Comprehensive vulnerability scanner for containers
- **Database Updates**: Configured for offline mode using PersistentVolumeClaims
- **OpenShift Integration**: Scans images directly from internal registry

##### Grype (Anchore) - On-Premise
- **Deployment**: Custom BuildConfig with Docker strategy
- **ImageStream**: `grype-scanner:custom` in internal registry
- **Capabilities**: Vulnerability scanner with SBOM support
- **Database Storage**: Uses OpenShift PVC for vulnerability database
- **OpenShift Integration**: Integrates with OpenShift image registry API

##### Snyk - Hybrid (via Snyk Broker)
- **Deployment**: DeploymentConfig with Snyk Broker and CR Agent sidecars
- **OpenShift Registry Support**: Native integration with OpenShift internal registry
- **Security**: 
  - Broker runs in OpenShift with restricted SCC
  - No source code leaves the cluster
  - Filtered connection to Snyk Cloud
- **Configuration**: Environment-specific ConfigMaps and Secrets

##### Clair (CoreOS/Red Hat) - On-Premise
- **Deployment**: StatefulSet with PostgreSQL backend
- **OpenShift Integration**: Designed for Red Hat ecosystem
- **Storage**: Uses OpenShift Container Storage (OCS) for database
- **API Access**: Internal service with cluster networking

##### Nuclei (ProjectDiscovery) - On-Premise
- **Deployment**: Job-based execution for on-demand scanning
- **Template Management**: ConfigMaps for custom templates
- **Storage**: PVC for template repository
- **OpenShift Features**: CronJobs for template updates

#### 3. **Data Layer**

##### PostgreSQL
- **Deployment**: Using OpenShift's PostgreSQL ImageStream
- **Version**: PostgreSQL 14 from Red Hat catalog
- **Storage**: OCS RBD StorageClass for persistent data
- **High Availability**: Configured with OpenShift's database templates

##### Redis
- **Deployment**: DeploymentConfig with persistent storage
- **Purpose**: Job queue and result caching
- **Storage**: OCS RBD for data persistence
- **Security**: Password authentication via Secrets

#### 4. **DefectDojo Integration**
- **Deployment**: Separate OpenShift project for isolation
- **Access**: OpenShift Route with TLS termination
- **Features**:
  - Vulnerability tracking and lifecycle management
  - Compliance reporting with OpenShift audit logs
  - Integration with OpenShift monitoring
  - RBAC integration with OpenShift users/groups

## OpenShift-Specific Features

### Security Context Constraints (SCC)

Three custom SCCs for different security requirements:
1. **vuln-scanner-scc**: For scanner pods (restricted privileges)
2. **snyk-broker-scc**: For Snyk Broker (network access)
3. **defectdojo-scc**: For DefectDojo components

### OpenShift Pipelines (Tekton)

Automated scanning pipelines with:
- **Pipeline Triggers**: Webhooks, ImageStream changes, scheduled scans
- **Task Library**: Reusable tasks for each scanner
- **EventListeners**: Automatic triggering on image updates
- **Pipeline Runs**: Managed through OpenShift Console

### OpenShift GitOps (ArgoCD)

Declarative deployment management:
- **Application Sets**: Multi-environment deployments
- **Sync Policies**: Automated synchronization
- **Kustomize Overlays**: Environment-specific configurations
- **Health Checks**: Custom health assessment for OpenShift resources

### Monitoring Integration

- **OpenShift Monitoring**: Native integration with cluster monitoring
- **ServiceMonitors**: Prometheus metrics collection
- **Grafana Dashboards**: Custom security dashboards
- **AlertManager**: Security alert routing

## Deployment Architecture

### OpenShift Projects Structure

```
vuln-scanning/          # Main scanning components
├── scan-orchestrator
├── redis
├── postgresql
├── snyk-broker
└── scanner-jobs

vuln-defectdojo/       # DefectDojo deployment
├── defectdojo-django
├── defectdojo-nginx
└── defectdojo-postgresql

vuln-monitoring/       # Monitoring stack
├── grafana
└── custom-alerts

vuln-scanner-jobs/     # Job execution namespace
└── [dynamic scanner jobs]
```

### Network Architecture

- **Internal Communication**: Service mesh with mTLS
- **External Access**: OpenShift Routes with edge TLS
- **Network Policies**: Strict ingress/egress controls
- **DNS**: Cluster DNS for service discovery

### Storage Architecture

- **Storage Classes**: 
  - OCS RBD for databases
  - OCS CephFS for shared data
- **PersistentVolumeClaims**: 
  - 100GB for PostgreSQL
  - 50GB for Redis
  - 500GB for scan results
- **Backup**: Velero integration for cluster backup

## Data Flow

### Scanning Pipeline in OpenShift

1. **Trigger Phase**
   - OpenShift Pipeline trigger (webhook/scheduled)
   - ImageStream change detection
   - Manual trigger via OpenShift Console

2. **Image Retrieval**
   - Pull from OpenShift internal registry
   - ImageStreamTag resolution
   - Layer caching in OCS

3. **Parallel Scanning**
   - Tekton Pipeline orchestration
   - OpenShift Jobs for scanner execution
   - Result storage in PVCs

4. **Result Processing**
   - Aggregate results in orchestrator pod
   - Store in PostgreSQL
   - Upload to DefectDojo via internal service

5. **Notification**
   - OpenShift monitoring alerts
   - Integration with cluster notifications
   - DefectDojo notifications

## Deployment Guide

### Prerequisites

- OpenShift 4.10+ cluster
- OpenShift Container Storage (OCS) configured
- OpenShift Pipelines Operator installed
- OpenShift GitOps Operator installed
- Cluster admin access for SCC creation

### Quick Start

1. **Clone the repository**
```bash
git clone https://github.com/your-org/vuln-scanner-platform
cd vuln-scanner-platform
```

2. **Run the OpenShift deployment script**
```bash
./scripts/deploy-openshift.sh \
  --cluster https://api.cluster.example.com:6443 \
  --token <your-token> \
  --domain apps.example.com
```

3. **Access the platform**
- Scanner API: `https://scanner-api.apps.example.com`
- DefectDojo: `https://defectdojo.apps.example.com`
- Grafana: `https://grafana-scanner.apps.example.com`

### Using Helm

```bash
helm install vuln-scanner ./helm/vuln-scanner \
  -f helm/vuln-scanner/values-openshift.yaml \
  --namespace vuln-scanning \
  --create-namespace
```

### Using OpenShift Templates

```bash
oc process -f openshift/openshift-template.yaml \
  -p CLUSTER_DOMAIN=apps.example.com \
  -p SNYK_BROKER_TOKEN=<token> | oc apply -f -
```

### Using GitOps (ArgoCD)

```bash
oc apply -f openshift/gitops/argocd-application.yaml
```

## Configuration

### Scanner Configuration

Each scanner can be configured via ConfigMaps in the `vuln-scanning` project:
- `trivy-config`: Trivy scanner settings
- `grype-config`: Grype scanner settings
- `snyk-broker-config`: Snyk Broker configuration
- `orchestrator-config`: Main orchestrator settings

### Security Configuration

1. **Network Policies**: Edit `openshift/network-policies.yaml`
2. **SCCs**: Modify `openshift/scc-scanner.yaml`
3. **RBAC**: Update service account permissions in `openshift/rbac.yaml`

### Pipeline Configuration

Customize scanning pipelines in `openshift/pipelines/`:
- Modify scanner tasks
- Adjust trigger conditions
- Configure scanning schedules

## Monitoring & Observability

### Metrics

- Scanner performance metrics exposed on `/metrics`
- OpenShift monitoring integration via ServiceMonitors
- Custom Grafana dashboards for security insights

### Logging

- Centralized logging via OpenShift Logging
- Log aggregation in Elasticsearch
- Security event correlation

### Alerts

Pre-configured alerts for:
- High severity vulnerabilities detected
- Scanner failures
- DefectDojo integration issues
- Resource constraints

## Security Considerations

### Data Protection
- All data encrypted at rest using OCS encryption
- TLS for all communications
- Secrets management via OpenShift Secrets

### Access Control
- OpenShift RBAC for user access
- Service account permissions limited by SCC
- Network policies for traffic isolation

### Compliance
- Audit logging enabled
- Compliance reports via DefectDojo
- Integration with OpenShift Compliance Operator

## Troubleshooting

### Common Issues

1. **Scanner pods not starting**
   - Check SCC assignments: `oc get scc vuln-scanner-scc -o yaml`
   - Verify service account permissions

2. **Image pulls failing**
   - Check ImageStream status: `oc get is -n vuln-scanning`
   - Verify registry credentials

3. **Pipeline failures**
   - Check Tekton logs: `tkn pipelinerun logs -n vuln-scanning`
   - Verify webhook configuration

### Debug Commands

```bash
# Check pod status
oc get pods -n vuln-scanning

# View orchestrator logs
oc logs -f deployment/scan-orchestrator -n vuln-scanning

# Check pipeline runs
tkn pipelinerun list -n vuln-scanning

# Verify routes
oc get routes -n vuln-scanning
```

## Contributing

Please see [CONTRIBUTING.md](CONTRIBUTING.md) for development setup and contribution guidelines.

## License

This project is licensed under the MIT License - see [LICENSE](LICENSE) file for details.

## Support

For issues and feature requests, please use the [GitHub Issues](https://github.com/your-org/vuln-scanner-platform/issues) page.

## Roadmap

- [ ] Integration with OpenShift Service Mesh
- [ ] Support for OpenShift Virtualization scanning
- [ ] Advanced ML-based vulnerability prioritization
- [ ] Integration with Red Hat Advanced Cluster Security (ACS)
- [ ] Multi-cluster deployment support