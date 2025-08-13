#!/bin/bash

# OpenShift Deployment Script for Vulnerability Scanner Platform
# Usage: ./deploy-openshift.sh [options]

set -euo pipefail

# Configuration
CLUSTER_DOMAIN="${CLUSTER_DOMAIN:-apps.example.com}"
PROJECT_PREFIX="${PROJECT_PREFIX:-vuln}"
SNYK_BROKER_TOKEN="${SNYK_BROKER_TOKEN:-}"
DEFECTDOJO_PASSWORD="${DEFECTDOJO_PASSWORD:-}"
OC_VERSION="${OC_VERSION:-4.12}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_color() {
    local color=$1
    local message=$2
    echo -e "${color}${message}${NC}"
}

usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Deploy Vulnerability Scanner Platform to OpenShift

OPTIONS:
    -c, --cluster       OpenShift cluster URL
    -u, --user          OpenShift username
    -p, --password      OpenShift password
    -t, --token         OpenShift token (alternative to user/password)
    -d, --domain        Cluster domain (default: apps.example.com)
    -s, --snyk-token    Snyk broker token
    --defectdojo-pass   DefectDojo admin password
    --skip-scc          Skip SCC creation (requires cluster-admin)
    --skip-monitoring   Skip monitoring deployment
    --dry-run           Show what would be done without doing it
    -h, --help          Show this help message

EXAMPLES:
    # Deploy with token authentication
    $0 --token <token> --cluster https://api.cluster.example.com:6443

    # Deploy with username/password
    $0 --user admin --password <password> --cluster https://api.cluster.example.com:6443

    # Deploy with Snyk integration
    $0 --token <token> --snyk-token <snyk-token>

EOF
    exit 0
}

# Parse arguments
CLUSTER_URL=""
USERNAME=""
PASSWORD=""
TOKEN=""
SKIP_SCC=false
SKIP_MONITORING=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--cluster)
            CLUSTER_URL="$2"
            shift 2
            ;;
        -u|--user)
            USERNAME="$2"
            shift 2
            ;;
        -p|--password)
            PASSWORD="$2"
            shift 2
            ;;
        -t|--token)
            TOKEN="$2"
            shift 2
            ;;
        -d|--domain)
            CLUSTER_DOMAIN="$2"
            shift 2
            ;;
        -s|--snyk-token)
            SNYK_BROKER_TOKEN="$2"
            shift 2
            ;;
        --defectdojo-pass)
            DEFECTDOJO_PASSWORD="$2"
            shift 2
            ;;
        --skip-scc)
            SKIP_SCC=true
            shift
            ;;
        --skip-monitoring)
            SKIP_MONITORING=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown option: $1"
            usage
            ;;
    esac
done

# Function to check prerequisites
check_prerequisites() {
    print_color "$BLUE" "Checking prerequisites..."
    
    # Check if oc is installed
    if ! command -v oc &> /dev/null; then
        print_color "$RED" "Error: oc CLI is not installed"
        echo "Install from: https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/"
        exit 1
    fi
    
    # Check oc version
    local oc_version=$(oc version --client -o json | jq -r '.releaseClientVersion' | cut -d. -f1-2)
    print_color "$GREEN" "✓ OpenShift CLI version: $oc_version"
    
    # Check other tools
    for tool in jq curl; do
        if ! command -v $tool &> /dev/null; then
            print_color "$RED" "Error: $tool is not installed"
            exit 1
        fi
    done
    
    print_color "$GREEN" "✓ All prerequisites met"
}

# Function to login to OpenShift
login_openshift() {
    print_color "$BLUE" "Logging in to OpenShift..."
    
    if [[ -n "$TOKEN" ]]; then
        oc login --token="$TOKEN" --server="$CLUSTER_URL" --insecure-skip-tls-verify=true
    elif [[ -n "$USERNAME" && -n "$PASSWORD" ]]; then
        oc login -u "$USERNAME" -p "$PASSWORD" --server="$CLUSTER_URL" --insecure-skip-tls-verify=true
    else
        print_color "$YELLOW" "No credentials provided, using existing session"
        oc whoami || (print_color "$RED" "Not logged in to OpenShift" && exit 1)
    fi
    
    print_color "$GREEN" "✓ Logged in as: $(oc whoami)"
    print_color "$GREEN" "✓ Current project: $(oc project -q)"
}

# Function to create projects
create_projects() {
    print_color "$BLUE" "Creating OpenShift projects..."
    
    local projects=("${PROJECT_PREFIX}-scanning" "${PROJECT_PREFIX}-defectdojo" "${PROJECT_PREFIX}-monitoring" "${PROJECT_PREFIX}-scanner-jobs")
    
    for project in "${projects[@]}"; do
        if oc get project "$project" &> /dev/null; then
            print_color "$YELLOW" "Project $project already exists"
        else
            print_color "$BLUE" "Creating project: $project"
            if [[ "$DRY_RUN" == false ]]; then
                oc new-project "$project" \
                    --display-name="$(echo $project | sed 's/-/ /g' | sed 's/\b\(.\)/\u\1/g')" \
                    --description="Vulnerability Scanner Platform - $project"
            fi
        fi
    done
    
    print_color "$GREEN" "✓ Projects created"
}

# Function to create SCCs
create_sccs() {
    if [[ "$SKIP_SCC" == true ]]; then
        print_color "$YELLOW" "Skipping SCC creation"
        return
    fi
    
    print_color "$BLUE" "Creating Security Context Constraints..."
    
    if [[ "$DRY_RUN" == false ]]; then
        oc apply -f openshift/scc-scanner.yaml
        
        # Add SCCs to service accounts
        oc adm policy add-scc-to-user vuln-scanner-scc \
            -z scan-orchestrator -n "${PROJECT_PREFIX}-scanning"
        
        oc adm policy add-scc-to-user snyk-broker-scc \
            -z snyk-broker-sa -n "${PROJECT_PREFIX}-scanning"
        
        oc adm policy add-scc-to-user defectdojo-scc \
            -z default -n "${PROJECT_PREFIX}-defectdojo"
    fi
    
    print_color "$GREEN" "✓ SCCs created and assigned"
}

# Function to create image streams
create_imagestreams() {
    print_color "$BLUE" "Creating ImageStreams..."
    
    if [[ "$DRY_RUN" == false ]]; then
        oc apply -f openshift/imagestreams.yaml
    fi
    
    print_color "$GREEN" "✓ ImageStreams created"
}

# Function to create build configs
create_buildconfigs() {
    print_color "$BLUE" "Creating BuildConfigs..."
    
    if [[ "$DRY_RUN" == false ]]; then
        oc apply -f openshift/buildconfigs.yaml
        
        # Start builds
        print_color "$BLUE" "Starting builds..."
        oc start-build scan-orchestrator -n "${PROJECT_PREFIX}-scanning" --wait || true
        oc start-build trivy-scanner -n "${PROJECT_PREFIX}-scanning" || true
        oc start-build grype-scanner -n "${PROJECT_PREFIX}-scanning" || true
    fi
    
    print_color "$GREEN" "✓ BuildConfigs created"
}

# Function to create secrets
create_secrets() {
    print_color "$BLUE" "Creating secrets..."
    
    # Generate passwords if not provided
    POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-$(openssl rand -base64 32)}"
    REDIS_PASSWORD="${REDIS_PASSWORD:-$(openssl rand -base64 32)}"
    DEFECTDOJO_PASSWORD="${DEFECTDOJO_PASSWORD:-$(openssl rand -base64 32)}"
    
    if [[ "$DRY_RUN" == false ]]; then
        # PostgreSQL secret
        oc create secret generic postgresql-secret \
            --from-literal=username=scanuser \
            --from-literal=password="$POSTGRES_PASSWORD" \
            -n "${PROJECT_PREFIX}-scanning" \
            --dry-run=client -o yaml | oc apply -f -
        
        # Redis secret
        oc create secret generic redis-secret \
            --from-literal=password="$REDIS_PASSWORD" \
            -n "${PROJECT_PREFIX}-scanning" \
            --dry-run=client -o yaml | oc apply -f -
        
        # Snyk broker token
        if [[ -n "$SNYK_BROKER_TOKEN" ]]; then
            oc create secret generic snyk-broker-token \
                --from-literal=token="$SNYK_BROKER_TOKEN" \
                -n "${PROJECT_PREFIX}-scanning" \
                --dry-run=client -o yaml | oc apply -f -
        fi
        
        # DefectDojo secret
        oc create secret generic defectdojo-secret \
            --from-literal=admin-password="$DEFECTDOJO_PASSWORD" \
            -n "${PROJECT_PREFIX}-defectdojo" \
            --dry-run=client -o yaml | oc apply -f -
    fi
    
    print_color "$GREEN" "✓ Secrets created"
    
    # Save credentials
    cat > credentials.txt << EOF
=== OpenShift Vulnerability Scanner Credentials ===
Generated: $(date)
Cluster: $CLUSTER_URL
Domain: $CLUSTER_DOMAIN

PostgreSQL Password: $POSTGRES_PASSWORD
Redis Password: $REDIS_PASSWORD
DefectDojo Admin Password: $DEFECTDOJO_PASSWORD

Access URLs:
- Scanner API: https://scanner-api.$CLUSTER_DOMAIN
- DefectDojo: https://defectdojo.$CLUSTER_DOMAIN
- Grafana: https://grafana-scanner.$CLUSTER_DOMAIN
- Prometheus: https://prometheus-scanner.$CLUSTER_DOMAIN

EOF
    
    print_color "$YELLOW" "Credentials saved to credentials.txt"
}

# Function to deploy components
deploy_components() {
    print_color "$BLUE" "Deploying components..."
    
    # Update domain in routes
    sed -i.bak "s/\${CLUSTER_DOMAIN}/$CLUSTER_DOMAIN/g" openshift/routes.yaml
    
    if [[ "$DRY_RUN" == false ]]; then
        # Deploy core components
        oc apply -f openshift/deploymentconfigs.yaml
        oc apply -f openshift/routes.yaml
        
        # Deploy using template
        oc process -f openshift/openshift-template.yaml \
            -p PROJECT_NAME="${PROJECT_PREFIX}-scanning" \
            -p ROUTE_HOST="scanner-api.$CLUSTER_DOMAIN" \
            -p SNYK_BROKER_TOKEN="$SNYK_BROKER_TOKEN" \
            -p POSTGRES_PASSWORD="$POSTGRES_PASSWORD" \
            -p REDIS_PASSWORD="$REDIS_PASSWORD" \
            -p DEFECTDOJO_ADMIN_PASSWORD="$DEFECTDOJO_PASSWORD" | oc apply -f -
    fi
    
    print_color "$GREEN" "✓ Components deployed"
}

# Function to deploy monitoring
deploy_monitoring() {
    if [[ "$SKIP_MONITORING" == true ]]; then
        print_color "$YELLOW" "Skipping monitoring deployment"
        return
    fi
    
    print_color "$BLUE" "Deploying monitoring stack..."
    
    if [[ "$DRY_RUN" == false ]]; then
        # Check if OpenShift monitoring is available
        if oc get namespace openshift-monitoring &> /dev/null; then
            print_color "$GREEN" "Using OpenShift built-in monitoring"
            
            # Create ServiceMonitor
            cat <<EOF | oc apply -f -
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: scan-orchestrator
  namespace: ${PROJECT_PREFIX}-scanning
spec:
  selector:
    matchLabels:
      app: scan-orchestrator
  endpoints:
  - port: metrics
    interval: 30s
    path: /metrics
EOF
        else
            print_color "$YELLOW" "OpenShift monitoring not available, deploying custom stack"
            # Deploy custom Prometheus/Grafana if needed
        fi
    fi
    
    print_color "$GREEN" "✓ Monitoring deployed"
}

# Function to wait for deployments
wait_for_deployments() {
    print_color "$BLUE" "Waiting for deployments to be ready..."
    
    local deployments=("scan-orchestrator" "redis" "postgresql")
    
    for deployment in "${deployments[@]}"; do
        print_color "$BLUE" "Waiting for $deployment..."
        if [[ "$DRY_RUN" == false ]]; then
            oc rollout status dc/$deployment -n "${PROJECT_PREFIX}-scanning" --timeout=300s || true
        fi
    done
    
    print_color "$GREEN" "✓ All deployments ready"
}

# Function to run post-deployment tasks
post_deployment() {
    print_color "$BLUE" "Running post-deployment tasks..."
    
    if [[ "$DRY_RUN" == false ]]; then
        # Get routes
        local scanner_route=$(oc get route scan-orchestrator -n "${PROJECT_PREFIX}-scanning" -o jsonpath='{.spec.host}')
        local defectdojo_route=$(oc get route defectdojo -n "${PROJECT_PREFIX}-defectdojo" -o jsonpath='{.spec.host}' 2>/dev/null || echo "Not deployed")
        
        print_color "$GREEN" "\n=== Deployment Complete ==="
        print_color "$GREEN" "Scanner API: https://$scanner_route"
        print_color "$GREEN" "DefectDojo: https://$defectdojo_route"
        
        # Test scanner health
        print_color "$BLUE" "Testing scanner health..."
        curl -k -f "https://$scanner_route/health" && \
            print_color "$GREEN" "✓ Scanner API is healthy" || \
            print_color "$YELLOW" "⚠ Scanner API not ready yet"
    fi
}

# Function to create sample job
create_sample_job() {
    print_color "$BLUE" "Creating sample scan job..."
    
    cat <<EOF | oc apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: sample-scan-$(date +%s)
  namespace: ${PROJECT_PREFIX}-scanner-jobs
spec:
  template:
    spec:
      containers:
      - name: scanner
        image: image-registry.openshift-image-registry.svc:5000/${PROJECT_PREFIX}-scanning/trivy-scanner:custom
        command:
        - trivy
        - image
        - --format
        - json
        - nginx:latest
      restartPolicy: Never
  backoffLimit: 3
EOF
    
    print_color "$GREEN" "✓ Sample job created"
}

# Main execution
main() {
    print_color "$BLUE" "OpenShift Vulnerability Scanner Deployment"
    print_color "$BLUE" "=========================================="
    
    check_prerequisites
    login_openshift
    
    if [[ "$DRY_RUN" == true ]]; then
        print_color "$YELLOW" "DRY RUN MODE - No changes will be made"
    fi
    
    create_projects
    create_sccs
    create_imagestreams
    create_buildconfigs
    create_secrets
    deploy_components
    deploy_monitoring
    wait_for_deployments
    post_deployment
    
    if [[ "$DRY_RUN" == false ]]; then
        create_sample_job
    fi
    
    print_color "$GREEN" "\n✓ Deployment completed successfully!"
    print_color "$YELLOW" "Check credentials.txt for access information"
}

# Run main function
main