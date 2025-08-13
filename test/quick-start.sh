#!/bin/bash

# Quick Start Script for Testing on Single-Node OpenShift
# Supports: CRC (CodeReady Containers), MicroShift, SNO

set -e

echo "======================================"
echo "Vulnerability Scanner Quick Start Test"
echo "======================================"

# Detect OpenShift environment
detect_environment() {
    if crc status 2>/dev/null | grep -q "Running"; then
        echo "Detected: CodeReady Containers (CRC)"
        ENV_TYPE="CRC"
        
        # Set CRC environment
        eval $(crc oc-env)
        
        # Get credentials
        echo "Getting CRC credentials..."
        KUBEADMIN_PASS=$(crc console --credentials | grep kubeadmin | awk '{print $NF}')
        
        # Login
        oc login -u kubeadmin -p $KUBEADMIN_PASS https://api.crc.testing:6443 --insecure-skip-tls-verify
        
    elif systemctl is-active --quiet microshift; then
        echo "Detected: MicroShift"
        ENV_TYPE="MICROSHIFT"
        
        # Copy kubeconfig
        mkdir -p ~/.kube
        sudo cat /var/lib/microshift/resources/kubeadmin/kubeconfig > ~/.kube/config
        
    elif oc get nodes 2>/dev/null | grep -q "node"; then
        echo "Detected: OpenShift Cluster"
        ENV_TYPE="OPENSHIFT"
        
    else
        echo "No OpenShift environment detected!"
        echo ""
        echo "Please install one of the following:"
        echo "1. CRC (CodeReady Containers):"
        echo "   crc setup && crc start"
        echo ""
        echo "2. MicroShift:"
        echo "   sudo dnf install -y microshift"
        echo "   sudo systemctl enable --now microshift"
        echo ""
        exit 1
    fi
    
    # Show cluster info
    echo ""
    echo "Cluster Information:"
    echo "===================="
    oc version
    echo ""
    echo "Nodes:"
    oc get nodes
    echo ""
}

# Install prerequisites
install_prerequisites() {
    echo "Checking prerequisites..."
    
    # Check for required tools
    MISSING_TOOLS=""
    
    for tool in oc curl jq; do
        if ! command -v $tool &> /dev/null; then
            MISSING_TOOLS="$MISSING_TOOLS $tool"
        fi
    done
    
    if [ ! -z "$MISSING_TOOLS" ]; then
        echo "Missing tools:$MISSING_TOOLS"
        echo "Please install missing tools and try again."
        exit 1
    fi
    
    echo "✓ All prerequisites met"
}

# Deploy minimal test
deploy_test() {
    echo ""
    echo "Deploying Test Environment"
    echo "=========================="
    
    # Create namespace
    echo "Creating test namespace..."
    oc new-project vuln-test --display-name="Scanner Test" 2>/dev/null || {
        echo "Project already exists, cleaning up..."
        oc delete all --all -n vuln-test
        sleep 5
    }
    
    # Apply minimal deployment
    echo "Deploying components..."
    
    # Check if minimal-deployment.yaml exists
    if [ -f "test/minimal-deployment.yaml" ]; then
        oc apply -f test/minimal-deployment.yaml
    else
        # Create inline if file doesn't exist
        cat <<EOF | oc apply -f -
apiVersion: v1
kind: List
items:
- apiVersion: v1
  kind: ConfigMap
  metadata:
    name: test-config
    namespace: vuln-test
  data:
    message: "Scanner test configuration"
    
- apiVersion: apps/v1
  kind: Deployment
  metadata:
    name: test-scanner
    namespace: vuln-test
  spec:
    replicas: 1
    selector:
      matchLabels:
        app: test-scanner
    template:
      metadata:
        labels:
          app: test-scanner
      spec:
        containers:
        - name: scanner
          image: python:3.9-alpine
          command: ["python", "-m", "http.server", "8080"]
          ports:
          - containerPort: 8080
          resources:
            limits:
              memory: "128Mi"
              cpu: "250m"
              
- apiVersion: v1
  kind: Service
  metadata:
    name: test-scanner
    namespace: vuln-test
  spec:
    selector:
      app: test-scanner
    ports:
    - port: 8080
      targetPort: 8080
      
- apiVersion: route.openshift.io/v1
  kind: Route
  metadata:
    name: test-scanner
    namespace: vuln-test
  spec:
    to:
      kind: Service
      name: test-scanner
    port:
      targetPort: 8080
EOF
    fi
    
    # Wait for deployment
    echo "Waiting for deployment to be ready..."
    sleep 5
    
    # Check deployment status with timeout
    TIMEOUT=60
    ELAPSED=0
    
    while [ $ELAPSED -lt $TIMEOUT ]; do
        if oc get deployment -n vuln-test 2>/dev/null | grep -q "1/1"; then
            echo "✓ Deployment ready"
            break
        fi
        echo -n "."
        sleep 2
        ELAPSED=$((ELAPSED + 2))
    done
    
    if [ $ELAPSED -ge $TIMEOUT ]; then
        echo ""
        echo "⚠ Deployment timeout - continuing anyway"
    fi
}

# Run basic tests
run_basic_tests() {
    echo ""
    echo "Running Basic Tests"
    echo "==================="
    
    # Test 1: Check pods
    echo -n "1. Checking pods... "
    if oc get pods -n vuln-test --no-headers | grep -q "Running"; then
        echo "✓ PASS"
    else
        echo "✗ FAIL"
    fi
    
    # Test 2: Check services
    echo -n "2. Checking services... "
    if oc get svc -n vuln-test --no-headers | grep -q "test-scanner\|scan-orchestrator"; then
        echo "✓ PASS"
    else
        echo "✗ FAIL"
    fi
    
    # Test 3: Check routes
    echo -n "3. Checking routes... "
    if oc get routes -n vuln-test --no-headers 2>/dev/null | grep -q "test-scanner\|scan-orchestrator"; then
        ROUTE_URL=$(oc get route -n vuln-test -o jsonpath='{.items[0].spec.host}' 2>/dev/null)
        echo "✓ PASS (URL: $ROUTE_URL)"
    else
        echo "⚠ WARN (Routes may not be available)"
    fi
    
    # Test 4: Run Trivy scan
    echo -n "4. Running Trivy scan test... "
    if oc run trivy-test-$(date +%s) \
        --image=aquasec/trivy:latest \
        --rm -i \
        --restart=Never \
        -n vuln-test \
        -- trivy image --download-db-only &> /dev/null; then
        echo "✓ PASS"
    else
        echo "⚠ WARN (Trivy test skipped)"
    fi
    
    # Test 5: Check resource usage
    echo -n "5. Checking resource usage... "
    if [ "$ENV_TYPE" = "CRC" ]; then
        # CRC has limited resources
        echo "⚠ SKIP (Limited resources on CRC)"
    else
        oc adm top pods -n vuln-test 2>/dev/null || echo "⚠ SKIP (Metrics not available)"
    fi
}

# Display access information
show_access_info() {
    echo ""
    echo "Access Information"
    echo "=================="
    
    if [ "$ENV_TYPE" = "CRC" ]; then
        echo "Console URL: $(crc console --url)"
        echo "Username: kubeadmin"
        echo "Password: $(crc console --credentials | grep kubeadmin | awk '{print $NF}')"
    fi
    
    echo ""
    echo "Test Namespace: vuln-test"
    echo "View pods: oc get pods -n vuln-test"
    echo "View logs: oc logs -l app=test-scanner -n vuln-test"
    
    # Get route if exists
    ROUTE_URL=$(oc get route -n vuln-test -o jsonpath='{.items[0].spec.host}' 2>/dev/null)
    if [ ! -z "$ROUTE_URL" ]; then
        echo "Application URL: https://$ROUTE_URL"
    fi
    
    echo ""
    echo "Port Forwarding (alternative access):"
    echo "oc port-forward svc/test-scanner 8080:8080 -n vuln-test"
    echo "Then access: http://localhost:8080"
}

# Cleanup function
cleanup() {
    echo ""
    echo "Cleanup Options"
    echo "==============="
    echo "To delete test namespace:"
    echo "  oc delete project vuln-test"
    echo ""
    echo "To stop CRC:"
    echo "  crc stop"
}

# Main execution
main() {
    # Detect environment
    detect_environment
    
    # Install prerequisites
    install_prerequisites
    
    # Deploy test environment
    deploy_test
    
    # Run tests
    run_basic_tests
    
    # Show access information
    show_access_info
    
    # Show cleanup options
    cleanup
    
    echo ""
    echo "======================================"
    echo "Quick Start Test Complete!"
    echo "======================================"
    echo ""
    echo "Next Steps:"
    echo "1. Review the test results above"
    echo "2. Access the OpenShift console to view deployments"
    echo "3. Run the full test suite: ./test/run-tests.sh"
    echo "4. Deploy the complete platform: ./scripts/deploy-openshift.sh"
    echo ""
}

# Run main
main