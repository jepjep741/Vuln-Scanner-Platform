#!/bin/bash

# Backup and Restore Script for Vulnerability Scanner Infrastructure
# Usage: ./backup-restore.sh [backup|restore] [options]

set -euo pipefail

# Configuration
BACKUP_DIR="${BACKUP_DIR:-/backup}"
S3_BUCKET="${S3_BUCKET:-vuln-scanner-backups}"
S3_ENDPOINT="${S3_ENDPOINT:-minio.local:9000}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
ENCRYPTION_KEY="${ENCRYPTION_KEY:-}"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

# Namespaces to backup
NAMESPACES=(
    "vuln-scanning"
    "defectdojo"
    "scanner-jobs"
    "monitoring"
)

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
Usage: $0 [backup|restore|list|verify] [OPTIONS]

Backup and restore vulnerability scanner infrastructure.

COMMANDS:
    backup          Create a new backup
    restore         Restore from a backup
    list           List available backups
    verify         Verify backup integrity
    cleanup        Remove old backups

OPTIONS:
    -t, --type      Backup type: full, incremental, config (default: full)
    -n, --name      Backup name (default: auto-generated)
    -d, --dest      Destination: local, s3, nfs (default: local)
    -f, --file      Backup file to restore from
    -k, --key       Encryption key for backup
    --dry-run       Show what would be done without doing it
    -v, --verbose   Enable verbose output
    -h, --help      Show this help message

EXAMPLES:
    # Create full backup
    $0 backup --type full --dest s3

    # Restore from specific backup
    $0 restore --file backup_20240115_120000.tar.gz

    # List available backups
    $0 list --dest s3

    # Clean up old backups
    $0 cleanup --retention 30

EOF
    exit 0
}

# Parse arguments
COMMAND=""
BACKUP_TYPE="full"
BACKUP_NAME=""
DESTINATION="local"
RESTORE_FILE=""
DRY_RUN=false
VERBOSE=false

while [[ $# -gt 0 ]]; do
    case $1 in
        backup|restore|list|verify|cleanup)
            COMMAND="$1"
            shift
            ;;
        -t|--type)
            BACKUP_TYPE="$2"
            shift 2
            ;;
        -n|--name)
            BACKUP_NAME="$2"
            shift 2
            ;;
        -d|--dest)
            DESTINATION="$2"
            shift 2
            ;;
        -f|--file)
            RESTORE_FILE="$2"
            shift 2
            ;;
        -k|--key)
            ENCRYPTION_KEY="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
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
            echo "Unknown option: $1"
            usage
            ;;
    esac
done

# Validate command
if [[ -z "$COMMAND" ]]; then
    print_color "$RED" "Error: No command specified"
    usage
fi

# Function to backup PostgreSQL databases
backup_postgres() {
    local namespace=$1
    local service=$2
    local database=$3
    local backup_file=$4
    
    print_color "$BLUE" "Backing up PostgreSQL database: $database"
    
    kubectl exec -n "$namespace" "$service" -- \
        pg_dump -U postgres -d "$database" --no-owner --no-acl | \
        gzip > "$backup_file"
}

# Function to backup Redis
backup_redis() {
    local namespace=$1
    local service=$2
    local backup_file=$3
    
    print_color "$BLUE" "Backing up Redis data"
    
    kubectl exec -n "$namespace" "$service" -- \
        redis-cli --rdb /tmp/dump.rdb BGSAVE
    
    sleep 5
    
    kubectl cp "$namespace/$service:/tmp/dump.rdb" "$backup_file"
}

# Function to backup Kubernetes resources
backup_k8s_resources() {
    local namespace=$1
    local backup_dir=$2
    
    print_color "$BLUE" "Backing up Kubernetes resources for namespace: $namespace"
    
    # Backup all resources
    for resource in deployment statefulset service configmap secret ingress pvc; do
        kubectl get "$resource" -n "$namespace" -o yaml > \
            "$backup_dir/${namespace}-${resource}.yaml" 2>/dev/null || true
    done
}

# Function to backup persistent volumes
backup_persistent_volumes() {
    local backup_dir=$1
    
    print_color "$BLUE" "Backing up persistent volume data"
    
    # Get all PVCs
    for namespace in "${NAMESPACES[@]}"; do
        kubectl get pvc -n "$namespace" -o json | \
            jq -r '.items[].metadata.name' | while read -r pvc; do
            
            # Create a job to backup PVC data
            cat <<EOF | kubectl apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: backup-pvc-${pvc}-${TIMESTAMP}
  namespace: $namespace
spec:
  template:
    spec:
      containers:
      - name: backup
        image: busybox
        command: ['tar', 'czf', '/backup/${pvc}.tar.gz', '/data']
        volumeMounts:
        - name: data
          mountPath: /data
        - name: backup
          mountPath: /backup
      volumes:
      - name: data
        persistentVolumeClaim:
          claimName: $pvc
      - name: backup
        hostPath:
          path: $backup_dir
      restartPolicy: Never
EOF
            
            # Wait for job to complete
            kubectl wait --for=condition=complete \
                job/backup-pvc-${pvc}-${TIMESTAMP} \
                -n "$namespace" \
                --timeout=300s
            
            # Clean up job
            kubectl delete job backup-pvc-${pvc}-${TIMESTAMP} -n "$namespace"
        done
    done
}

# Function to create full backup
create_full_backup() {
    local backup_name="${BACKUP_NAME:-backup_full_${TIMESTAMP}}"
    local backup_path="${BACKUP_DIR}/${backup_name}"
    
    print_color "$GREEN" "Creating full backup: $backup_name"
    
    # Create backup directory
    mkdir -p "$backup_path"
    
    # Backup databases
    backup_postgres "vuln-scanning" "postgres-0" "scandb" \
        "$backup_path/postgres-scandb.sql.gz"
    
    backup_postgres "defectdojo" "defectdojo-postgresql-0" "defectdojo" \
        "$backup_path/postgres-defectdojo.sql.gz"
    
    backup_postgres "vuln-scanning" "clair-db-0" "clair" \
        "$backup_path/postgres-clair.sql.gz"
    
    # Backup Redis
    backup_redis "vuln-scanning" "redis-0" "$backup_path/redis-dump.rdb"
    
    # Backup Kubernetes resources
    for namespace in "${NAMESPACES[@]}"; do
        backup_k8s_resources "$namespace" "$backup_path"
    done
    
    # Backup persistent volumes
    backup_persistent_volumes "$backup_path"
    
    # Backup DefectDojo media files
    kubectl exec -n defectdojo defectdojo-0 -- \
        tar czf - /app/media | cat > "$backup_path/defectdojo-media.tar.gz"
    
    # Create backup manifest
    cat > "$backup_path/manifest.json" <<EOF
{
    "timestamp": "$(date -Iseconds)",
    "type": "full",
    "namespaces": $(echo "${NAMESPACES[@]}" | jq -R 'split(" ")'),
    "components": {
        "databases": ["scandb", "defectdojo", "clair"],
        "cache": ["redis"],
        "storage": ["persistent-volumes", "media-files"]
    },
    "version": "1.0.0"
}
EOF
    
    # Compress backup
    tar czf "${backup_path}.tar.gz" -C "${BACKUP_DIR}" "${backup_name}"
    
    # Encrypt if key provided
    if [[ -n "$ENCRYPTION_KEY" ]]; then
        openssl enc -aes-256-cbc -salt -in "${backup_path}.tar.gz" \
            -out "${backup_path}.tar.gz.enc" -k "$ENCRYPTION_KEY"
        rm "${backup_path}.tar.gz"
        backup_file="${backup_path}.tar.gz.enc"
    else
        backup_file="${backup_path}.tar.gz"
    fi
    
    # Upload to destination
    case $DESTINATION in
        s3)
            upload_to_s3 "$backup_file"
            ;;
        nfs)
            upload_to_nfs "$backup_file"
            ;;
        local)
            print_color "$GREEN" "Backup saved locally: $backup_file"
            ;;
    esac
    
    # Clean up temporary directory
    rm -rf "$backup_path"
    
    print_color "$GREEN" "✓ Backup completed successfully: $backup_name"
}

# Function to upload to S3
upload_to_s3() {
    local file=$1
    
    print_color "$BLUE" "Uploading to S3: $S3_BUCKET"
    
    aws s3 cp "$file" "s3://${S3_BUCKET}/$(basename "$file")" \
        --endpoint-url "http://${S3_ENDPOINT}"
    
    # Remove local file after successful upload
    rm "$file"
}

# Function to restore from backup
restore_from_backup() {
    local backup_file="$RESTORE_FILE"
    
    if [[ -z "$backup_file" ]]; then
        print_color "$RED" "Error: No backup file specified"
        exit 1
    fi
    
    print_color "$YELLOW" "WARNING: This will restore from backup: $backup_file"
    print_color "$YELLOW" "All current data will be overwritten!"
    read -p "Are you sure? (yes/no): " confirm
    
    if [[ "$confirm" != "yes" ]]; then
        print_color "$RED" "Restore cancelled"
        exit 0
    fi
    
    # Download from S3 if needed
    if [[ "$DESTINATION" == "s3" ]]; then
        aws s3 cp "s3://${S3_BUCKET}/$(basename "$backup_file")" "$backup_file" \
            --endpoint-url "http://${S3_ENDPOINT}"
    fi
    
    # Decrypt if encrypted
    if [[ "$backup_file" == *.enc ]]; then
        if [[ -z "$ENCRYPTION_KEY" ]]; then
            print_color "$RED" "Error: Encryption key required for encrypted backup"
            exit 1
        fi
        openssl enc -aes-256-cbc -d -in "$backup_file" \
            -out "${backup_file%.enc}" -k "$ENCRYPTION_KEY"
        backup_file="${backup_file%.enc}"
    fi
    
    # Extract backup
    local restore_dir="/tmp/restore_${TIMESTAMP}"
    mkdir -p "$restore_dir"
    tar xzf "$backup_file" -C "$restore_dir"
    
    # Find the backup directory
    backup_dir=$(find "$restore_dir" -maxdepth 1 -type d | grep -v "^$restore_dir$" | head -1)
    
    # Restore databases
    print_color "$BLUE" "Restoring PostgreSQL databases..."
    
    kubectl exec -i -n vuln-scanning postgres-0 -- \
        psql -U postgres < <(gunzip < "$backup_dir/postgres-scandb.sql.gz")
    
    kubectl exec -i -n defectdojo defectdojo-postgresql-0 -- \
        psql -U postgres < <(gunzip < "$backup_dir/postgres-defectdojo.sql.gz")
    
    kubectl exec -i -n vuln-scanning clair-db-0 -- \
        psql -U postgres < <(gunzip < "$backup_dir/postgres-clair.sql.gz")
    
    # Restore Redis
    print_color "$BLUE" "Restoring Redis data..."
    kubectl cp "$backup_dir/redis-dump.rdb" vuln-scanning/redis-0:/data/dump.rdb
    kubectl exec -n vuln-scanning redis-0 -- redis-cli shutdown nosave
    kubectl rollout restart statefulset/redis -n vuln-scanning
    
    # Restore Kubernetes resources
    print_color "$BLUE" "Restoring Kubernetes resources..."
    for namespace in "${NAMESPACES[@]}"; do
        for resource_file in "$backup_dir"/${namespace}-*.yaml; do
            [[ -f "$resource_file" ]] || continue
            kubectl apply -f "$resource_file"
        done
    done
    
    # Restore media files
    print_color "$BLUE" "Restoring DefectDojo media files..."
    kubectl exec -i -n defectdojo defectdojo-0 -- \
        tar xzf - -C / < "$backup_dir/defectdojo-media.tar.gz"
    
    # Clean up
    rm -rf "$restore_dir"
    
    print_color "$GREEN" "✓ Restore completed successfully"
}

# Function to list backups
list_backups() {
    print_color "$BLUE" "Available backups:"
    
    case $DESTINATION in
        s3)
            aws s3 ls "s3://${S3_BUCKET}/" \
                --endpoint-url "http://${S3_ENDPOINT}" | \
                grep -E "backup.*\.tar\.gz(\.enc)?$"
            ;;
        local)
            ls -lh "${BACKUP_DIR}"/backup*.tar.gz* 2>/dev/null || \
                print_color "$YELLOW" "No backups found"
            ;;
    esac
}

# Function to verify backup
verify_backup() {
    local backup_file="$RESTORE_FILE"
    
    if [[ -z "$backup_file" ]]; then
        print_color "$RED" "Error: No backup file specified"
        exit 1
    fi
    
    print_color "$BLUE" "Verifying backup: $backup_file"
    
    # Check file exists
    if [[ ! -f "$backup_file" ]]; then
        print_color "$RED" "Backup file not found"
        exit 1
    fi
    
    # Verify archive integrity
    if tar tzf "$backup_file" > /dev/null 2>&1; then
        print_color "$GREEN" "✓ Archive integrity verified"
    else
        print_color "$RED" "✗ Archive corrupted or invalid"
        exit 1
    fi
    
    # Extract and verify manifest
    local temp_dir="/tmp/verify_${TIMESTAMP}"
    mkdir -p "$temp_dir"
    tar xzf "$backup_file" -C "$temp_dir" --wildcards "*/manifest.json"
    
    if [[ -f "$temp_dir"/*/manifest.json ]]; then
        print_color "$GREEN" "✓ Manifest found"
        cat "$temp_dir"/*/manifest.json | jq .
    else
        print_color "$YELLOW" "⚠ No manifest found (older backup format)"
    fi
    
    rm -rf "$temp_dir"
}

# Function to cleanup old backups
cleanup_old_backups() {
    print_color "$BLUE" "Cleaning up backups older than $RETENTION_DAYS days"
    
    case $DESTINATION in
        s3)
            # List and delete old S3 objects
            aws s3api list-objects \
                --bucket "$S3_BUCKET" \
                --endpoint-url "http://${S3_ENDPOINT}" \
                --query "Contents[?LastModified<='$(date -d "$RETENTION_DAYS days ago" -Iseconds)'].Key" \
                --output text | \
            while read -r key; do
                [[ -z "$key" ]] && continue
                print_color "$YELLOW" "Deleting: $key"
                if [[ "$DRY_RUN" == false ]]; then
                    aws s3 rm "s3://${S3_BUCKET}/$key" \
                        --endpoint-url "http://${S3_ENDPOINT}"
                fi
            done
            ;;
        local)
            find "$BACKUP_DIR" -name "backup*.tar.gz*" \
                -mtime +$RETENTION_DAYS -print | \
            while read -r file; do
                print_color "$YELLOW" "Deleting: $file"
                if [[ "$DRY_RUN" == false ]]; then
                    rm "$file"
                fi
            done
            ;;
    esac
    
    print_color "$GREEN" "✓ Cleanup completed"
}

# Main execution
case $COMMAND in
    backup)
        create_full_backup
        ;;
    restore)
        restore_from_backup
        ;;
    list)
        list_backups
        ;;
    verify)
        verify_backup
        ;;
    cleanup)
        cleanup_old_backups
        ;;
    *)
        print_color "$RED" "Unknown command: $COMMAND"
        usage
        ;;
esac