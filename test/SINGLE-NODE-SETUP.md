# Single-Node OpenShift (SNO) Test Environment Setup

## Overview
This guide provides instructions for setting up and testing the vulnerability scanner platform on a single-node OpenShift cluster, perfect for development, testing, and proof-of-concept deployments.

## Prerequisites

### Hardware Requirements (Minimum for SNO)
- **CPU**: 8 vCPUs (16 recommended)
- **Memory**: 32 GB RAM (64 GB recommended)
- **Storage**: 250 GB disk space
- **Network**: Static IP address

### Software Options

## Option 1: CodeReady Containers (CRC) - Easiest for Testing

### Install CRC (Local OpenShift 4.x)
```bash
# Download CRC (OpenShift Local)
wget https://developers.redhat.com/content-gateway/rest/mirror/pub/openshift-v4/clients/crc/latest/crc-linux-amd64.tar.xz
tar -xf crc-linux-amd64.tar.xz
sudo mv crc-linux-*/crc /usr/local/bin/

# Setup CRC (requires Red Hat account for pull secret)
crc setup

# Configure CRC for our workload
crc config set cpus 8
crc config set memory 32768
crc config set disk-size 100
crc config set enable-cluster-monitoring true

# Start CRC
crc start

# Get credentials
crc console --credentials

# Setup oc CLI
eval $(crc oc-env)

# Login as admin
oc login -u kubeadmin -p $(crc console --credentials | grep kubeadmin | awk '{print $NF}') https://api.crc.testing:6443
```

## Option 2: MicroShift - Lightweight Edge OpenShift

### Install MicroShift (RHEL 9)
```bash
# Enable repositories
sudo subscription-manager repos \
  --enable rhocp-4.14-for-rhel-9-x86_64-rpms \
  --enable fast-datapath-for-rhel-9-x86_64-rpms

# Install MicroShift
sudo dnf install -y microshift

# Configure firewall
sudo firewall-cmd --permanent --zone=public --add-port=6443/tcp
sudo firewall-cmd --permanent --zone=public --add-port=80/tcp
sudo firewall-cmd --permanent --zone=public --add-port=443/tcp
sudo firewall-cmd --permanent --zone=public --add-port=5353/udp
sudo firewall-cmd --reload

# Start MicroShift
sudo systemctl enable --now microshift

# Install oc CLI
sudo dnf install -y openshift-clients

# Copy kubeconfig
mkdir -p ~/.kube
sudo cat /var/lib/microshift/resources/kubeadmin/kubeconfig > ~/.kube/config

# Verify
oc get nodes
```

## Option 3: Single Node OpenShift (SNO) - Production-Like

### Assisted Installer Method
```bash
# Use the Assisted Installer Service
# Visit: https://console.redhat.com/openshift/assisted-installer/clusters

# Or use the following automated approach:

# Download OpenShift Installer
wget https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/openshift-install-linux.tar.gz
tar -xf openshift-install-linux.tar.gz
sudo mv openshift-install /usr/local/bin/

# Create install config for SNO
cat > install-config.yaml <<EOF
apiVersion: v1
baseDomain: example.com
compute:
- name: worker
  replicas: 0
controlPlane:
  name: master
  replicas: 1
metadata:
  name: sno-test
networking:
  networkType: OVNKubernetes
  clusterNetwork:
  - cidr: 10.128.0.0/14
    hostPrefix: 23
  serviceNetwork:
  - 172.30.0.0/16
platform:
  none: {}
bootstrapInPlace:
  installationDisk: /dev/sda
pullSecret: '${PULL_SECRET}'
sshKey: '${SSH_PUBLIC_KEY}'
EOF

# Create ISO for SNO installation
openshift-install create single-node-ignition-config --dir=.

# Boot from ISO and wait for installation
```

## Minimal Test Configuration

Once you have OpenShift running, apply this minimal configuration:

### 1. Create Minimal Projects
```bash
# Create only essential projects for testing
oc new-project vuln-test \
  --display-name="Vulnerability Scanner Test" \
  --description="Minimal test deployment"
```

### 2. Apply Minimal Resources
Create `test/minimal-deployment.yaml`:
```yaml
apiVersion: v1
kind: List
items:
# ConfigMap for orchestrator
- apiVersion: v1
  kind: ConfigMap
  metadata:
    name: orchestrator-config
    namespace: vuln-test
  data:
    config.yaml: |
      server:
        port: 8080
      scanners:
        trivy:
          enabled: true
        grype:
          enabled: false  # Disabled for minimal test
        snyk:
          enabled: false  # Disabled for minimal test
        clair:
          enabled: false  # Disabled for minimal test
        nuclei:
          enabled: false  # Disabled for minimal test

# Simple Deployment (not DeploymentConfig for testing)
- apiVersion: apps/v1
  kind: Deployment
  metadata:
    name: scan-orchestrator
    namespace: vuln-test
  spec:
    replicas: 1
    selector:
      matchLabels:
        app: scan-orchestrator
    template:
      metadata:
        labels:
          app: scan-orchestrator
      spec:
        containers:
        - name: orchestrator
          image: quay.io/your-org/scan-orchestrator:test
          ports:
          - containerPort: 8080
          resources:
            requests:
              memory: "256Mi"
              cpu: "250m"
            limits:
              memory: "512Mi"
              cpu: "500m"
          volumeMounts:
          - name: config
            mountPath: /etc/orchestrator
        volumes:
        - name: config
          configMap:
            name: orchestrator-config

# Service
- apiVersion: v1
  kind: Service
  metadata:
    name: scan-orchestrator
    namespace: vuln-test
  spec:
    selector:
      app: scan-orchestrator
    ports:
    - port: 8080
      targetPort: 8080

# Route
- apiVersion: route.openshift.io/v1
  kind: Route
  metadata:
    name: scan-orchestrator
    namespace: vuln-test
  spec:
    to:
      kind: Service
      name: scan-orchestrator
    port:
      targetPort: 8080
    tls:
      termination: edge
      insecureEdgeTerminationPolicy: Redirect

# Trivy Job for testing
- apiVersion: batch/v1
  kind: Job
  metadata:
    name: trivy-test-scan
    namespace: vuln-test
  spec:
    template:
      spec:
        containers:
        - name: trivy
          image: aquasec/trivy:latest
          command:
          - trivy
          - image
          - --format
          - json
          - --output
          - /tmp/scan-results.json
          - nginx:latest
          resources:
            requests:
              memory: "512Mi"
              cpu: "250m"
            limits:
              memory: "1Gi"
              cpu: "500m"
        restartPolicy: Never
```

### 3. Deploy Minimal Test
```bash
# Apply minimal configuration
oc apply -f test/minimal-deployment.yaml

# Check deployment
oc get all -n vuln-test
```

## Test Cases

### Test Case 1: Basic Connectivity
```bash
#!/bin/bash
echo "=== Test Case 1: Basic Connectivity ==="

# Check if pods are running
echo -n "Checking orchestrator pod... "
if oc get pods -n vuln-test | grep scan-orchestrator | grep Running > /dev/null; then
    echo "✓ PASSED"
else
    echo "✗ FAILED"
    exit 1
fi

# Check service endpoint
echo -n "Checking service... "
if oc get svc scan-orchestrator -n vuln-test > /dev/null 2>&1; then
    echo "✓ PASSED"
else
    echo "✗ FAILED"
    exit 1
fi

# Check route
echo -n "Checking route... "
ROUTE=$(oc get route scan-orchestrator -n vuln-test -o jsonpath='{.spec.host}')
if [ ! -z "$ROUTE" ]; then
    echo "✓ PASSED (Route: $ROUTE)"
else
    echo "✗ FAILED"
    exit 1
fi
```

### Test Case 2: Scanner Functionality
```bash
#!/bin/bash
echo "=== Test Case 2: Scanner Functionality ==="

# Run a test scan job
echo "Creating test scan job..."
oc apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: test-scan-$(date +%s)
  namespace: vuln-test
spec:
  template:
    spec:
      containers:
      - name: trivy
        image: aquasec/trivy:latest
        command:
        - sh
        - -c
        - |
          echo "Scanning nginx:latest..."
          trivy image --format json nginx:latest > /tmp/results.json
          if [ -s /tmp/results.json ]; then
            echo "✓ Scan completed successfully"
            exit 0
          else
            echo "✗ Scan failed"
            exit 1
          fi
      restartPolicy: Never
EOF

# Wait for job completion
echo -n "Waiting for scan to complete... "
for i in {1..30}; do
    if oc get jobs -n vuln-test | grep test-scan | grep "1/1" > /dev/null; then
        echo "✓ PASSED"
        break
    fi
    sleep 2
done
```

### Test Case 3: Resource Constraints
```bash
#!/bin/bash
echo "=== Test Case 3: Resource Constraints ==="

# Check resource usage
echo "Checking resource consumption..."
oc adm top pods -n vuln-test

# Verify limits are respected
echo -n "Checking if pods respect resource limits... "
POD=$(oc get pods -n vuln-test -l app=scan-orchestrator -o jsonpath='{.items[0].metadata.name}')
MEMORY=$(oc get pod $POD -n vuln-test -o jsonpath='{.spec.containers[0].resources.limits.memory}')
if [ "$MEMORY" == "512Mi" ]; then
    echo "✓ PASSED"
else
    echo "✗ FAILED"
fi
```

### Test Case 4: Pipeline Test (if Tekton is available)
```bash
#!/bin/bash
echo "=== Test Case 4: Pipeline Test ==="

# Check if pipelines operator is installed
if oc get crd pipelines.tekton.dev > /dev/null 2>&1; then
    echo "Tekton is installed, running pipeline test..."
    
    # Create a simple pipeline
    oc apply -f - <<EOF
apiVersion: tekton.dev/v1beta1
kind: Pipeline
metadata:
  name: test-scan-pipeline
  namespace: vuln-test
spec:
  tasks:
  - name: scan
    taskSpec:
      steps:
      - name: trivy-scan
        image: aquasec/trivy:latest
        script: |
          #!/bin/sh
          trivy image nginx:latest
EOF
    
    # Create PipelineRun
    oc create -f - <<EOF
apiVersion: tekton.dev/v1beta1
kind: PipelineRun
metadata:
  generateName: test-scan-run-
  namespace: vuln-test
spec:
  pipelineRef:
    name: test-scan-pipeline
EOF
    
    echo "✓ Pipeline created and started"
else
    echo "⚠ Tekton not installed, skipping pipeline test"
fi
```

## Automated Test Script

Create `test/run-tests.sh`:
```bash
#!/bin/bash
set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "========================================="
echo "Vulnerability Scanner Platform Test Suite"
echo "========================================="

# Check OpenShift connection
echo -e "\n${YELLOW}Checking OpenShift connection...${NC}"
if oc whoami > /dev/null 2>&1; then
    echo -e "${GREEN}✓ Connected to OpenShift as: $(oc whoami)${NC}"
    echo -e "${GREEN}✓ Server: $(oc whoami --show-server)${NC}"
else
    echo -e "${RED}✗ Not connected to OpenShift${NC}"
    exit 1
fi

# Check cluster type
if oc get nodes | grep -q "master"; then
    NODE_COUNT=$(oc get nodes --no-headers | wc -l)
    echo -e "${GREEN}✓ OpenShift cluster detected ($NODE_COUNT nodes)${NC}"
else
    echo -e "${YELLOW}⚠ Running on non-standard OpenShift${NC}"
fi

# Create test namespace
echo -e "\n${YELLOW}Setting up test environment...${NC}"
oc new-project vuln-test --display-name="Test Environment" 2>/dev/null || echo "Project exists"

# Deploy minimal configuration
echo -e "\n${YELLOW}Deploying minimal test configuration...${NC}"
oc apply -f test/minimal-deployment.yaml

# Wait for deployment
echo -e "\n${YELLOW}Waiting for deployment to be ready...${NC}"
oc wait --for=condition=available --timeout=300s \
    deployment/scan-orchestrator -n vuln-test || true

# Run test cases
TESTS_PASSED=0
TESTS_FAILED=0

run_test() {
    local test_name=$1
    local test_command=$2
    
    echo -e "\n${YELLOW}Running: $test_name${NC}"
    if eval $test_command; then
        echo -e "${GREEN}✓ $test_name PASSED${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${RED}✗ $test_name FAILED${NC}"
        ((TESTS_FAILED++))
    fi
}

# Test 1: Pod Status
run_test "Pod Status Check" \
    "oc get pods -n vuln-test --no-headers | grep -E 'Running|Completed'"

# Test 2: Service Availability
run_test "Service Availability" \
    "oc get svc scan-orchestrator -n vuln-test"

# Test 3: Route Creation
run_test "Route Accessibility" \
    "oc get route scan-orchestrator -n vuln-test"

# Test 4: ConfigMap Mounting
run_test "ConfigMap Mount" \
    "oc exec deployment/scan-orchestrator -n vuln-test -- ls /etc/orchestrator/config.yaml 2>/dev/null"

# Test 5: Simple Scan Job
run_test "Trivy Scan Job" \
    "oc create job test-scan-$(date +%s) --from=cronjob/scanner 2>/dev/null || \
     oc run trivy-test --image=aquasec/trivy:latest --rm -i --restart=Never -- \
     trivy image --download-db-only"

# Test 6: Resource Limits
run_test "Resource Limits" \
    "oc get deployment scan-orchestrator -n vuln-test -o json | \
     grep -q '\"limits\"'"

# Summary
echo -e "\n========================================="
echo -e "Test Results Summary"
echo -e "========================================="
echo -e "${GREEN}Passed: $TESTS_PASSED${NC}"
echo -e "${RED}Failed: $TESTS_FAILED${NC}"

if [ $TESTS_FAILED -eq 0 ]; then
    echo -e "\n${GREEN}✓ All tests passed successfully!${NC}"
    exit 0
else
    echo -e "\n${RED}✗ Some tests failed. Please review the output.${NC}"
    exit 1
fi
```

## Quick Test Deployment

For the fastest possible test:

```bash
# 1. Start CRC (easiest option)
crc start

# 2. Login
eval $(crc oc-env)
oc login -u kubeadmin -p $(crc console --credentials | grep kubeadmin | awk '{print $NF}')

# 3. Run quick test
cd vuln-scanner-platform
chmod +x test/run-tests.sh
./test/run-tests.sh

# 4. Check results
oc get all -n vuln-test
oc logs -l app=scan-orchestrator -n vuln-test
```

## Cleanup

```bash
# Delete test namespace
oc delete project vuln-test

# Stop CRC (if using)
crc stop

# Delete CRC (if needed)
crc delete
```

## Performance Tuning for Single Node

For single-node deployments, adjust resources:

```yaml
# Create test/single-node-values.yaml
resources:
  orchestrator:
    requests:
      cpu: 100m
      memory: 128Mi
    limits:
      cpu: 500m
      memory: 512Mi
  scanners:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      cpu: 1000m
      memory: 1Gi

replicas:
  orchestrator: 1
  redis: 1
  postgresql: 1

storage:
  postgresql: 10Gi
  redis: 5Gi
  scan-results: 20Gi
```

## Troubleshooting Single Node Issues

### Memory Issues
```bash
# Check node resources
oc adm top nodes

# Reduce resource requests
oc set resources deployment/scan-orchestrator \
  --requests=memory=128Mi,cpu=100m \
  -n vuln-test
```

### Storage Issues
```bash
# Use emptyDir for testing instead of PVC
oc set volume deployment/scan-orchestrator \
  --add --type=emptyDir --name=data \
  --mount-path=/data \
  -n vuln-test
```

### Network Issues (CRC)
```bash
# Port forward for local access
oc port-forward svc/scan-orchestrator 8080:8080 -n vuln-test

# Test locally
curl http://localhost:8080/health
```