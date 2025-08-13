#!/bin/bash

# Container Image Vulnerability Scanner Script
# Usage: ./scan-image.sh <image:tag> [options]

set -euo pipefail

# Configuration
ORCHESTRATOR_URL="${ORCHESTRATOR_URL:-http://localhost:8080}"
DEFECTDOJO_URL="${DEFECTDOJO_URL:-http://localhost:8090}"
SCAN_TIMEOUT="${SCAN_TIMEOUT:-3600}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-json}"
SEVERITY_THRESHOLD="${SEVERITY_THRESHOLD:-MEDIUM}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_color() {
    local color=$1
    local message=$2
    echo -e "${color}${message}${NC}"
}

# Function to show usage
usage() {
    cat << EOF
Usage: $0 IMAGE:TAG [OPTIONS]

Scan a container image for vulnerabilities using multiple scanners.

OPTIONS:
    -s, --scanners      Comma-separated list of scanners (default: trivy,grype,snyk)
    -t, --timeout       Scan timeout in seconds (default: 3600)
    -o, --output        Output format: json, sarif, table, html (default: json)
    -f, --file          Output file path (default: stdout)
    -T, --threshold     Severity threshold: CRITICAL, HIGH, MEDIUM, LOW (default: MEDIUM)
    -d, --defectdojo    Push results to DefectDojo (default: false)
    -p, --parallel      Run scanners in parallel (default: true)
    -c, --cache         Use cached results if available (default: false)
    -v, --verbose       Enable verbose output
    -h, --help          Show this help message

EXAMPLES:
    # Scan with default settings
    $0 nginx:latest

    # Scan with specific scanners
    $0 nginx:latest --scanners trivy,grype

    # Scan and push to DefectDojo
    $0 nginx:latest --defectdojo --threshold HIGH

    # Save results to file
    $0 nginx:latest --output json --file results.json

EOF
    exit 0
}

# Parse command line arguments
IMAGE=""
SCANNERS="trivy,grype,snyk"
OUTPUT_FILE=""
PUSH_TO_DOJO=false
PARALLEL=true
USE_CACHE=false
VERBOSE=false

while [[ $# -gt 0 ]]; do
    case $1 in
        -s|--scanners)
            SCANNERS="$2"
            shift 2
            ;;
        -t|--timeout)
            SCAN_TIMEOUT="$2"
            shift 2
            ;;
        -o|--output)
            OUTPUT_FORMAT="$2"
            shift 2
            ;;
        -f|--file)
            OUTPUT_FILE="$2"
            shift 2
            ;;
        -T|--threshold)
            SEVERITY_THRESHOLD="$2"
            shift 2
            ;;
        -d|--defectdojo)
            PUSH_TO_DOJO=true
            shift
            ;;
        -p|--parallel)
            PARALLEL="$2"
            shift 2
            ;;
        -c|--cache)
            USE_CACHE=true
            shift
            ;;
        -v|--verbose)
            VERBOSE=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            if [[ -z "$IMAGE" ]]; then
                IMAGE="$1"
            else
                echo "Unknown option: $1"
                usage
            fi
            shift
            ;;
    esac
done

# Validate required arguments
if [[ -z "$IMAGE" ]]; then
    print_color "$RED" "Error: Image name is required"
    usage
fi

# Function to check service availability
check_service() {
    local service_url=$1
    local service_name=$2
    
    if curl -s -o /dev/null -w "%{http_code}" "$service_url/health" | grep -q "200"; then
        print_color "$GREEN" "✓ $service_name is available"
        return 0
    else
        print_color "$RED" "✗ $service_name is not available at $service_url"
        return 1
    fi
}

# Function to trigger scan via orchestrator
trigger_scan() {
    local scan_request=$(cat <<EOF
{
    "image": "$IMAGE",
    "scanners": [$(echo "$SCANNERS" | sed 's/,/","/g' | sed 's/^/"/' | sed 's/$/"/')],
    "parallel": $PARALLEL,
    "use_cache": $USE_CACHE,
    "severity_threshold": "$SEVERITY_THRESHOLD",
    "timeout": $SCAN_TIMEOUT
}
EOF
)
    
    if [[ "$VERBOSE" == true ]]; then
        print_color "$BLUE" "Scan request:"
        echo "$scan_request" | jq .
    fi
    
    local response=$(curl -s -X POST \
        -H "Content-Type: application/json" \
        -d "$scan_request" \
        "$ORCHESTRATOR_URL/api/v1/scans")
    
    echo "$response" | jq -r '.scan_id'
}

# Function to poll scan status
poll_scan_status() {
    local scan_id=$1
    local start_time=$(date +%s)
    
    while true; do
        local current_time=$(date +%s)
        local elapsed=$((current_time - start_time))
        
        if [[ $elapsed -gt $SCAN_TIMEOUT ]]; then
            print_color "$RED" "Scan timeout after ${SCAN_TIMEOUT} seconds"
            return 1
        fi
        
        local status_response=$(curl -s "$ORCHESTRATOR_URL/api/v1/scans/$scan_id")
        local status=$(echo "$status_response" | jq -r '.status')
        
        case $status in
            "completed")
                print_color "$GREEN" "✓ Scan completed successfully"
                return 0
                ;;
            "failed")
                print_color "$RED" "✗ Scan failed"
                echo "$status_response" | jq -r '.error'
                return 1
                ;;
            "running"|"pending")
                if [[ "$VERBOSE" == true ]]; then
                    local progress=$(echo "$status_response" | jq -r '.progress // "0"')
                    echo -ne "\rScanning... Progress: ${progress}% (${elapsed}s elapsed)"
                fi
                sleep 5
                ;;
            *)
                print_color "$YELLOW" "Unknown status: $status"
                sleep 5
                ;;
        esac
    done
}

# Function to get scan results
get_scan_results() {
    local scan_id=$1
    local results=$(curl -s "$ORCHESTRATOR_URL/api/v1/scans/$scan_id/results")
    
    case $OUTPUT_FORMAT in
        json)
            echo "$results" | jq .
            ;;
        sarif)
            echo "$results" | jq '.sarif // .results'
            ;;
        table)
            echo "$results" | jq -r '.vulnerabilities[] | 
                [.severity, .vulnerability_id, .package_name, .installed_version, .fixed_version] | 
                @tsv' | column -t -s $'\t' -N "SEVERITY,CVE,PACKAGE,VERSION,FIX"
            ;;
        html)
            generate_html_report "$results"
            ;;
        *)
            echo "$results"
            ;;
    esac
}

# Function to generate HTML report
generate_html_report() {
    local results=$1
    cat <<EOF
<!DOCTYPE html>
<html>
<head>
    <title>Vulnerability Scan Report - $IMAGE</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 20px; }
        h1 { color: #333; }
        .summary { background: #f0f0f0; padding: 10px; margin: 20px 0; }
        .critical { color: #d32f2f; font-weight: bold; }
        .high { color: #f57c00; font-weight: bold; }
        .medium { color: #fbc02d; }
        .low { color: #388e3c; }
        table { border-collapse: collapse; width: 100%; }
        th, td { border: 1px solid #ddd; padding: 8px; text-align: left; }
        th { background-color: #4CAF50; color: white; }
        tr:nth-child(even) { background-color: #f2f2f2; }
    </style>
</head>
<body>
    <h1>Vulnerability Scan Report</h1>
    <div class="summary">
        <h2>Image: $IMAGE</h2>
        <p>Scan Date: $(date)</p>
        <p>Scanners Used: $SCANNERS</p>
    </div>
    <table>
        <tr>
            <th>Severity</th>
            <th>CVE ID</th>
            <th>Package</th>
            <th>Version</th>
            <th>Fixed Version</th>
            <th>Description</th>
        </tr>
EOF
    
    echo "$results" | jq -r '.vulnerabilities[] | 
        "<tr class=\"\(.severity | ascii_downcase)\">
            <td>\(.severity)</td>
            <td>\(.vulnerability_id)</td>
            <td>\(.package_name)</td>
            <td>\(.installed_version)</td>
            <td>\(.fixed_version // "N/A")</td>
            <td>\(.description | .[0:100])</td>
        </tr>"'
    
    cat <<EOF
    </table>
</body>
</html>
EOF
}

# Function to push results to DefectDojo
push_to_defectdojo() {
    local scan_id=$1
    
    print_color "$BLUE" "Pushing results to DefectDojo..."
    
    local response=$(curl -s -X POST \
        "$ORCHESTRATOR_URL/api/v1/scans/$scan_id/push-to-defectdojo")
    
    local success=$(echo "$response" | jq -r '.success')
    
    if [[ "$success" == "true" ]]; then
        print_color "$GREEN" "✓ Results pushed to DefectDojo successfully"
        echo "$response" | jq -r '.defectdojo_url'
    else
        print_color "$RED" "✗ Failed to push results to DefectDojo"
        echo "$response" | jq -r '.error'
        return 1
    fi
}

# Main execution
main() {
    print_color "$BLUE" "Container Vulnerability Scanner"
    print_color "$BLUE" "================================"
    
    # Check service availability
    print_color "$YELLOW" "Checking services..."
    check_service "$ORCHESTRATOR_URL" "Orchestrator" || exit 1
    
    if [[ "$PUSH_TO_DOJO" == true ]]; then
        check_service "$DEFECTDOJO_URL" "DefectDojo" || exit 1
    fi
    
    # Trigger scan
    print_color "$YELLOW" "Triggering scan for image: $IMAGE"
    SCAN_ID=$(trigger_scan)
    
    if [[ -z "$SCAN_ID" ]]; then
        print_color "$RED" "Failed to trigger scan"
        exit 1
    fi
    
    print_color "$GREEN" "Scan ID: $SCAN_ID"
    
    # Poll for scan completion
    print_color "$YELLOW" "Waiting for scan to complete..."
    poll_scan_status "$SCAN_ID" || exit 1
    
    # Get results
    print_color "$YELLOW" "Retrieving scan results..."
    RESULTS=$(get_scan_results "$SCAN_ID")
    
    # Output results
    if [[ -n "$OUTPUT_FILE" ]]; then
        echo "$RESULTS" > "$OUTPUT_FILE"
        print_color "$GREEN" "Results saved to: $OUTPUT_FILE"
    else
        echo "$RESULTS"
    fi
    
    # Push to DefectDojo if requested
    if [[ "$PUSH_TO_DOJO" == true ]]; then
        push_to_defectdojo "$SCAN_ID"
    fi
    
    # Check severity threshold
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        local critical_count=$(echo "$RESULTS" | jq '[.vulnerabilities[] | select(.severity == "CRITICAL")] | length')
        local high_count=$(echo "$RESULTS" | jq '[.vulnerabilities[] | select(.severity == "HIGH")] | length')
        local medium_count=$(echo "$RESULTS" | jq '[.vulnerabilities[] | select(.severity == "MEDIUM")] | length')
        local low_count=$(echo "$RESULTS" | jq '[.vulnerabilities[] | select(.severity == "LOW")] | length')
        
        print_color "$BLUE" "\nVulnerability Summary:"
        print_color "$RED" "  CRITICAL: $critical_count"
        print_color "$YELLOW" "  HIGH: $high_count"
        print_color "$YELLOW" "  MEDIUM: $medium_count"
        print_color "$GREEN" "  LOW: $low_count"
        
        # Exit with error if threshold exceeded
        case $SEVERITY_THRESHOLD in
            CRITICAL)
                [[ $critical_count -gt 0 ]] && exit 1
                ;;
            HIGH)
                [[ $critical_count -gt 0 || $high_count -gt 0 ]] && exit 1
                ;;
            MEDIUM)
                [[ $critical_count -gt 0 || $high_count -gt 0 || $medium_count -gt 0 ]] && exit 1
                ;;
            LOW)
                [[ $critical_count -gt 0 || $high_count -gt 0 || $medium_count -gt 0 || $low_count -gt 0 ]] && exit 1
                ;;
        esac
    fi
    
    print_color "$GREEN" "\n✓ Scan completed successfully!"
}

# Run main function
main