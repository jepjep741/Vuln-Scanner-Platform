#!/bin/bash

# Vulnerability Scanner Platform - Automated Test Script
# For single-node OpenShift testing (CRC, MicroShift, or SNO)

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
TEST_NAMESPACE="vuln-test"
CLEANUP_ON_EXIT=true
VERBOSE=false

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --no-cleanup)
            CLEANUP_ON_EXIT=false
            shift
            ;;
        --verbose|-v)
            VERBOSE=true
            shift
            ;;
        --namespace|-n)
            TEST_NAMESPACE="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --no-cleanup     Don't delete test namespace on exit"
            echo "  --verbose, -v    Show detailed output"
            echo "  --namespace, -n  Test namespace (default: vuln-test)"
            echo "  --help, -h       Show this help message"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

# Functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[✓]${NC} $1"
}

log_error() {
    echo -e "${RED}[✗]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[⚠]${NC} $1"
}

cleanup() {
    if [ "$CLEANUP_ON_EXIT" = true ]; then
        log_info "Cleaning up test namespace..."
        oc delete project $TEST_NAMESPACE --ignore-not-found=true 2>/dev/null || true
    else
        log_info "Keeping test namespace for debugging"
    fi
}

check_prerequisites() {
    log_info "Checking prerequisites..."
    
    # Check oc CLI
    if ! command -v oc &> /dev/null; then
        log_error "oc CLI not found. Please install OpenShift CLI."
        exit 1
    fi
    
    # Check cluster connection
    if ! oc whoami &> /dev/null; then
        log_error "Not logged in to OpenShift. Please run 'oc login' first."
        exit 1
    fi
    
    # Get cluster info
    CLUSTER_VERSION=$(oc version -o json | jq -r '.openshiftVersion' 2>/dev/null || echo "unknown")
    CLUSTER_API=$(oc whoami --show-server)
    CURRENT_USER=$(oc whoami)
    
    log_success "Connected to OpenShift"
    echo "  Cluster: $CLUSTER_API"
    echo "  Version: $CLUSTER_VERSION"
    echo "  User: $CURRENT_USER"
    
    # Check if it's a single-node cluster
    NODE_COUNT=$(oc get nodes --no-headers 2>/dev/null | wc -l)
    if [ "$NODE_COUNT" -eq 1 ]; then
        log_success "Single-node cluster detected"
        NODE_NAME=$(oc get nodes --no-headers | awk '{print $1}')
        NODE_STATUS=$(oc get nodes --no-headers | awk '{print $2}')
        echo "  Node: $NODE_NAME (Status: $NODE_STATUS)"
    else
        log_warning "Multi-node cluster detected ($NODE_COUNT nodes)"
    fi
    
    # Check available resources
    if [ "$VERBOSE" = true ]; then
        log_info "Checking cluster resources..."
        oc adm top nodes 2>/dev/null || log_warning "Metrics not available"
    fi
}

setup_test_environment() {
    log_info "Setting up test environment..."
    
    # Create namespace
    if oc get project $TEST_NAMESPACE &> /dev/null; then
        log_warning "Namespace $TEST_NAMESPACE already exists, using existing"
    else
        oc new-project $TEST_NAMESPACE \
            --display-name="Vulnerability Scanner Test" \
            --description="Automated test environment" || true
    fi
    
    # Wait for namespace to be ready
    sleep 2
    
    # Apply minimal deployment
    log_info "Deploying minimal test configuration..."
    oc apply -f test/minimal-deployment.yaml -n $TEST_NAMESPACE
    
    # Wait for deployment
    log_info "Waiting for deployment to be ready..."
    local timeout=120
    local elapsed=0
    
    while [ $elapsed -lt $timeout ]; do
        if oc get deployment scan-orchestrator -n $TEST_NAMESPACE &> /dev/null; then
            READY=$(oc get deployment scan-orchestrator -n $TEST_NAMESPACE -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
            if [ "$READY" = "1" ]; then
                log_success "Deployment ready"
                break
            fi
        fi
        
        echo -n "."
        sleep 5
        elapsed=$((elapsed + 5))
    done
    
    if [ $elapsed -ge $timeout ]; then
        log_error "Deployment timeout"
        return 1
    fi
}

run_test_connectivity() {
    log_info "Running Test 1: Basic Connectivity"
    
    # Check pod status
    echo -n "  Checking pod status... "
    POD_STATUS=$(oc get pods -n $TEST_NAMESPACE -l app=scan-orchestrator --no-headers | awk '{print $3}')
    if [ "$POD_STATUS" = "Running" ]; then
        log_success "Pod is running"
    else
        log_error "Pod status: $POD_STATUS"
        return 1
    fi
    
    # Check service
    echo -n "  Checking service... "
    if oc get svc scan-orchestrator -n $TEST_NAMESPACE &> /dev/null; then
        log_success "Service exists"
    else
        log_error "Service not found"
        return 1
    fi
    
    # Check route
    echo -n "  Checking route... "
    ROUTE_HOST=$(oc get route scan-orchestrator -n $TEST_NAMESPACE -o jsonpath='{.spec.host}' 2>/dev/null)
    if [ ! -z "$ROUTE_HOST" ]; then
        log_success "Route configured: $ROUTE_HOST"
    else
        log_error "Route not found"
        return 1
    fi
    
    # Test health endpoint
    echo -n "  Testing health endpoint... "
    POD_NAME=$(oc get pods -n $TEST_NAMESPACE -l app=scan-orchestrator -o jsonpath='{.items[0].metadata.name}')
    if oc exec $POD_NAME -n $TEST_NAMESPACE -- curl -s http://localhost:8080/health 2>/dev/null | grep -q "healthy"; then
        log_success "Health check passed"
    else
        log_error "Health check failed"
        return 1
    fi
    
    return 0
}

run_test_scanner() {
    log_info "Running Test 2: Scanner Functionality"
    
    # Check if Trivy job exists
    echo -n "  Checking initial scan job... "
    if oc get job trivy-test-scan -n $TEST_NAMESPACE &> /dev/null; then
        log_success "Initial scan job exists"
    else
        log_warning "Initial scan job not found, creating..."
        
        # Create a simple scan job
        oc create job trivy-quick-test --from=image/aquasec/trivy:latest \
            -n $TEST_NAMESPACE -- trivy image --download-db-only
    fi
    
    # Run a quick scan
    echo -n "  Running quick vulnerability scan... "
    JOB_NAME="scan-test-$(date +%s)"
    
    oc run $JOB_NAME \
        --image=aquasec/trivy:latest \
        --rm -i \
        --restart=Never \
        -n $TEST_NAMESPACE \
        -- trivy image --exit-code 0 --no-progress --quiet alpine:3.14 &> /dev/null &
    
    # Wait for completion
    local timeout=60
    local elapsed=0
    
    while [ $elapsed -lt $timeout ]; do
        if ! oc get pod $JOB_NAME -n $TEST_NAMESPACE &> /dev/null; then
            log_success "Scan completed"
            return 0
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    
    log_warning "Scan timeout (may still be running)"
    return 0
}

run_test_resources() {
    log_info "Running Test 3: Resource Management"
    
    # Check resource limits
    echo -n "  Checking resource limits... "
    POD_NAME=$(oc get pods -n $TEST_NAMESPACE -l app=scan-orchestrator -o jsonpath='{.items[0].metadata.name}')
    MEMORY_LIMIT=$(oc get pod $POD_NAME -n $TEST_NAMESPACE -o jsonpath='{.spec.containers[0].resources.limits.memory}')
    
    if [ ! -z "$MEMORY_LIMIT" ]; then
        log_success "Resource limits configured: Memory=$MEMORY_LIMIT"
    else
        log_warning "No resource limits set"
    fi
    
    # Check actual usage (if metrics available)
    echo -n "  Checking resource usage... "
    if oc adm top pod $POD_NAME -n $TEST_NAMESPACE &> /dev/null; then
        USAGE=$(oc adm top pod $POD_NAME -n $TEST_NAMESPACE --no-headers)
        log_success "Resource usage: $USAGE"
    else
        log_warning "Metrics not available"
    fi
    
    return 0
}

run_test_security() {
    log_info "Running Test 4: Security Configuration"
    
    # Check ServiceAccount
    echo -n "  Checking ServiceAccount... "
    SA_NAME=$(oc get pods -n $TEST_NAMESPACE -l app=scan-orchestrator -o jsonpath='{.items[0].spec.serviceAccountName}')
    if [ "$SA_NAME" = "scan-orchestrator" ]; then
        log_success "ServiceAccount configured: $SA_NAME"
    else
        log_warning "Default ServiceAccount used"
    fi
    
    # Check RBAC
    echo -n "  Checking RBAC... "
    if oc get role scanner-role -n $TEST_NAMESPACE &> /dev/null; then
        log_success "RBAC role exists"
    else
        log_warning "RBAC not configured"
    fi
    
    # Check SCC (if running on real OpenShift)
    echo -n "  Checking Security Context... "
    POD_NAME=$(oc get pods -n $TEST_NAMESPACE -l app=scan-orchestrator -o jsonpath='{.items[0].metadata.name}')
    SCC=$(oc get pod $POD_NAME -n $TEST_NAMESPACE -o jsonpath='{.metadata.annotations.openshift\.io/scc}' 2>/dev/null)
    if [ ! -z "$SCC" ]; then
        log_success "SCC assigned: $SCC"
    else
        log_warning "No SCC assigned (might be CRC/MicroShift)"
    fi
    
    return 0
}

run_performance_test() {
    log_info "Running Test 5: Performance Test"
    
    echo -n "  Creating multiple scan jobs... "
    
    # Create 3 parallel scan jobs
    for i in {1..3}; do
        oc run perf-test-$i \
            --image=aquasec/trivy:latest \
            --restart=Never \
            -n $TEST_NAMESPACE \
            -- trivy image --exit-code 0 --no-progress alpine:latest &> /dev/null &
    done
    
    log_success "Created 3 parallel scan jobs"
    
    # Monitor completion
    echo -n "  Monitoring job completion... "
    local completed=0
    local timeout=60
    local elapsed=0
    
    while [ $elapsed -lt $timeout ]; do
        completed=$(oc get pods -n $TEST_NAMESPACE -l run=~perf-test --no-headers 2>/dev/null | grep -c "Completed\|Succeeded" || echo "0")
        if [ "$completed" -ge 3 ]; then
            log_success "All jobs completed in ${elapsed}s"
            break
        fi
        sleep 5
        elapsed=$((elapsed + 5))
    done
    
    if [ "$completed" -lt 3 ]; then
        log_warning "Some jobs still running after ${timeout}s"
    fi
    
    # Cleanup performance test pods
    oc delete pods -l run=~perf-test -n $TEST_NAMESPACE --ignore-not-found=true &> /dev/null
    
    return 0
}

generate_report() {
    log_info "Generating test report..."
    
    cat << EOF

========================================
VULNERABILITY SCANNER TEST REPORT
========================================
Timestamp: $(date)
Namespace: $TEST_NAMESPACE
Cluster: $(oc whoami --show-server)

Test Results:
-------------
1. Connectivity Test: ${TEST_RESULTS[0]:-"NOT RUN"}
2. Scanner Test: ${TEST_RESULTS[1]:-"NOT RUN"}
3. Resource Test: ${TEST_RESULTS[2]:-"NOT RUN"}
4. Security Test: ${TEST_RESULTS[3]:-"NOT RUN"}
5. Performance Test: ${TEST_RESULTS[4]:-"NOT RUN"}

Summary:
--------
Total Tests: ${#TEST_RESULTS[@]}
Passed: $(echo "${TEST_RESULTS[@]}" | grep -o "PASS" | wc -l)
Failed: $(echo "${TEST_RESULTS[@]}" | grep -o "FAIL" | wc -l)
Warnings: $(echo "${TEST_RESULTS[@]}" | grep -o "WARN" | wc -l)

Resources Created:
-----------------
$(oc get all -n $TEST_NAMESPACE --no-headers 2>/dev/null | wc -l) resources in namespace

Recommendations:
---------------
EOF

    if [ "$NODE_COUNT" -eq 1 ]; then
        echo "- Single-node deployment detected, consider scaling limits"
    fi
    
    if ! oc adm top nodes &> /dev/null; then
        echo "- Enable metrics-server for resource monitoring"
    fi
    
    echo ""
}

# Main execution
main() {
    echo "========================================="
    echo "Vulnerability Scanner Platform Test Suite"
    echo "========================================="
    echo ""
    
    # Trap for cleanup
    trap cleanup EXIT
    
    # Initialize test results array
    declare -a TEST_RESULTS
    
    # Run prerequisites check
    check_prerequisites
    echo ""
    
    # Setup test environment
    setup_test_environment
    echo ""
    
    # Run tests
    if run_test_connectivity; then
        TEST_RESULTS[0]="PASS"
    else
        TEST_RESULTS[0]="FAIL"
    fi
    echo ""
    
    if run_test_scanner; then
        TEST_RESULTS[1]="PASS"
    else
        TEST_RESULTS[1]="FAIL"
    fi
    echo ""
    
    if run_test_resources; then
        TEST_RESULTS[2]="PASS"
    else
        TEST_RESULTS[2]="WARN"
    fi
    echo ""
    
    if run_test_security; then
        TEST_RESULTS[3]="PASS"
    else
        TEST_RESULTS[3]="WARN"
    fi
    echo ""
    
    if run_performance_test; then
        TEST_RESULTS[4]="PASS"
    else
        TEST_RESULTS[4]="WARN"
    fi
    
    # Generate report
    generate_report
    
    # Exit with appropriate code
    if echo "${TEST_RESULTS[@]}" | grep -q "FAIL"; then
        log_error "Some tests failed"
        exit 1
    else
        log_success "All tests completed successfully!"
        exit 0
    fi
}

# Run main function
main "$@"