# Makefile for Vulnerability Scanner Infrastructure
# Comprehensive automation for deployment and management

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Configuration
ENVIRONMENT ?= development
NAMESPACE_SCANNING ?= vuln-scanning
NAMESPACE_DOJO ?= defectdojo
NAMESPACE_MONITORING ?= monitoring
NAMESPACE_JOBS ?= scanner-jobs
REGISTRY ?= localhost:5000
HELM_TIMEOUT ?= 600
BACKUP_DIR ?= /backup
K8S_CONTEXT ?= $(shell kubectl config current-context)

# Colors for output
RED := \033[0;31m
GREEN := \033[0;32m
YELLOW := \033[1;33m
BLUE := \033[0;34m
NC := \033[0m # No Color

# Version management
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo "dev")
BUILD_DATE := $(shell date -u +'%Y-%m-%dT%H:%M:%SZ')
GIT_COMMIT := $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")

.PHONY: help
help: ## Show this help message
	@echo -e "$(BLUE)Vulnerability Scanner Infrastructure Makefile$(NC)"
	@echo -e "$(BLUE)==============================================$(NC)"
	@echo ""
	@echo -e "$(GREEN)Available targets:$(NC)"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  $(YELLOW)%-20s$(NC) %s\n", $$1, $$2}'
	@echo ""
	@echo -e "$(GREEN)Environment variables:$(NC)"
	@echo -e "  $(YELLOW)ENVIRONMENT$(NC)        Current: $(ENVIRONMENT)"
	@echo -e "  $(YELLOW)K8S_CONTEXT$(NC)        Current: $(K8S_CONTEXT)"
	@echo -e "  $(YELLOW)REGISTRY$(NC)           Current: $(REGISTRY)"
	@echo -e "  $(YELLOW)VERSION$(NC)            Current: $(VERSION)"

##@ Development

.PHONY: dev-setup
dev-setup: ## Set up local development environment
	@echo -e "$(BLUE)Setting up development environment...$(NC)"
	@docker-compose -f docker-compose.yml up -d
	@echo -e "$(GREEN)✓ Development environment ready$(NC)"
	@echo -e "$(YELLOW)Services:$(NC)"
	@echo "  - Orchestrator: http://localhost:8080"
	@echo "  - DefectDojo: http://localhost:8090"
	@echo "  - Grafana: http://localhost:3000"
	@echo "  - MinIO: http://localhost:9001"

.PHONY: dev-stop
dev-stop: ## Stop local development environment
	@echo -e "$(BLUE)Stopping development environment...$(NC)"
	@docker-compose -f docker-compose.yml down
	@echo -e "$(GREEN)✓ Development environment stopped$(NC)"

.PHONY: dev-clean
dev-clean: ## Clean up development environment and volumes
	@echo -e "$(YELLOW)⚠ This will delete all development data!$(NC)"
	@read -p "Are you sure? (y/N): " confirm && [ "$$confirm" = "y" ] || exit 1
	@docker-compose -f docker-compose.yml down -v
	@echo -e "$(GREEN)✓ Development environment cleaned$(NC)"

.PHONY: dev-logs
dev-logs: ## Show logs from development environment
	@docker-compose -f docker-compose.yml logs -f

##@ Build

.PHONY: build
build: build-orchestrator build-scanners ## Build all components

.PHONY: build-orchestrator
build-orchestrator: ## Build orchestrator image
	@echo -e "$(BLUE)Building orchestrator image...$(NC)"
	@docker build \
		--build-arg VERSION=$(VERSION) \
		--build-arg BUILD_DATE=$(BUILD_DATE) \
		--build-arg GIT_COMMIT=$(GIT_COMMIT) \
		-t $(REGISTRY)/scan-orchestrator:$(VERSION) \
		-t $(REGISTRY)/scan-orchestrator:latest \
		-f docker/orchestrator/Dockerfile .
	@echo -e "$(GREEN)✓ Orchestrator image built$(NC)"

.PHONY: build-scanners
build-scanners: ## Build scanner images
	@echo -e "$(BLUE)Building scanner images...$(NC)"
	@for scanner in trivy grype nuclei; do \
		echo -e "$(BLUE)Building $$scanner...$(NC)"; \
		docker build \
			--build-arg VERSION=$(VERSION) \
			-t $(REGISTRY)/scanner-$$scanner:$(VERSION) \
			-t $(REGISTRY)/scanner-$$scanner:latest \
			-f docker/scanners/$$scanner/Dockerfile . || true; \
	done
	@echo -e "$(GREEN)✓ Scanner images built$(NC)"

.PHONY: push
push: ## Push images to registry
	@echo -e "$(BLUE)Pushing images to registry...$(NC)"
	@docker push $(REGISTRY)/scan-orchestrator:$(VERSION)
	@docker push $(REGISTRY)/scan-orchestrator:latest
	@for scanner in trivy grype nuclei; do \
		docker push $(REGISTRY)/scanner-$$scanner:$(VERSION) || true; \
		docker push $(REGISTRY)/scanner-$$scanner:latest || true; \
	done
	@echo -e "$(GREEN)✓ Images pushed to registry$(NC)"

##@ Deployment

.PHONY: deploy
deploy: check-cluster deploy-infrastructure deploy-scanners deploy-monitoring ## Deploy complete infrastructure

.PHONY: check-cluster
check-cluster: ## Check Kubernetes cluster connectivity
	@echo -e "$(BLUE)Checking cluster connectivity...$(NC)"
	@kubectl cluster-info > /dev/null 2>&1 || (echo -e "$(RED)✗ Cannot connect to cluster$(NC)" && exit 1)
	@echo -e "$(GREEN)✓ Connected to cluster: $(K8S_CONTEXT)$(NC)"

.PHONY: create-namespaces
create-namespaces: ## Create all namespaces
	@echo -e "$(BLUE)Creating namespaces...$(NC)"
	@kubectl apply -f kubernetes/namespaces.yaml
	@echo -e "$(GREEN)✓ Namespaces created$(NC)"

.PHONY: deploy-infrastructure
deploy-infrastructure: create-namespaces ## Deploy core infrastructure
	@echo -e "$(BLUE)Deploying infrastructure...$(NC)"
	@kubectl apply -f kubernetes/storage-class.yaml
	@kubectl apply -f kubernetes/redis/
	@kubectl apply -f kubernetes/orchestrator/
	@echo -e "$(GREEN)✓ Infrastructure deployed$(NC)"

.PHONY: deploy-scanners
deploy-scanners: ## Deploy vulnerability scanners
	@echo -e "$(BLUE)Deploying scanners...$(NC)"
	@kubectl apply -f kubernetes/scanners/
	@echo -e "$(GREEN)✓ Scanners deployed$(NC)"

.PHONY: deploy-defectdojo
deploy-defectdojo: ## Deploy DefectDojo
	@echo -e "$(BLUE)Deploying DefectDojo...$(NC)"
	@helm repo add defectdojo https://raw.githubusercontent.com/DefectDojo/django-DefectDojo/helm-charts
	@helm repo update
	@helm upgrade --install defectdojo defectdojo/defectdojo \
		--namespace $(NAMESPACE_DOJO) \
		--create-namespace \
		--values helm/defectdojo-values.yaml \
		--wait --timeout $(HELM_TIMEOUT)s
	@echo -e "$(GREEN)✓ DefectDojo deployed$(NC)"

.PHONY: deploy-monitoring
deploy-monitoring: ## Deploy monitoring stack
	@echo -e "$(BLUE)Deploying monitoring stack...$(NC)"
	@helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
	@helm repo add grafana https://grafana.github.io/helm-charts
	@helm repo update
	@helm upgrade --install prometheus prometheus-community/kube-prometheus-stack \
		--namespace $(NAMESPACE_MONITORING) \
		--create-namespace \
		--values helm/monitoring-values.yaml \
		--wait --timeout $(HELM_TIMEOUT)s
	@kubectl apply -f monitoring/alerts.yml
	@echo -e "$(GREEN)✓ Monitoring deployed$(NC)"

.PHONY: deploy-helm
deploy-helm: ## Deploy using Helm chart
	@echo -e "$(BLUE)Deploying with Helm...$(NC)"
	@helm dependency update helm/vuln-scanner
	@helm upgrade --install vuln-scanner helm/vuln-scanner \
		--namespace $(NAMESPACE_SCANNING) \
		--create-namespace \
		--values helm/vuln-scanner/values.yaml \
		--values helm/vuln-scanner/values-$(ENVIRONMENT).yaml \
		--set global.registry=$(REGISTRY) \
		--set orchestrator.image.tag=$(VERSION) \
		--wait --timeout $(HELM_TIMEOUT)s
	@echo -e "$(GREEN)✓ Helm deployment complete$(NC)"

##@ Operations

.PHONY: scan
scan: ## Scan a container image (IMAGE=<image:tag>)
	@if [ -z "$(IMAGE)" ]; then \
		echo -e "$(RED)Error: IMAGE variable not set$(NC)"; \
		echo "Usage: make scan IMAGE=nginx:latest"; \
		exit 1; \
	fi
	@echo -e "$(BLUE)Scanning image: $(IMAGE)$(NC)"
	@./scripts/scan-image.sh $(IMAGE) --scanners trivy,grype,snyk --threshold MEDIUM

.PHONY: status
status: ## Show infrastructure status
	@echo -e "$(BLUE)Infrastructure Status$(NC)"
	@echo -e "$(BLUE)=====================$(NC)"
	@echo ""
	@echo -e "$(YELLOW)Namespaces:$(NC)"
	@kubectl get ns | grep -E "($(NAMESPACE_SCANNING)|$(NAMESPACE_DOJO)|$(NAMESPACE_MONITORING)|$(NAMESPACE_JOBS))"
	@echo ""
	@echo -e "$(YELLOW)Deployments:$(NC)"
	@kubectl get deployments -n $(NAMESPACE_SCANNING)
	@echo ""
	@echo -e "$(YELLOW)StatefulSets:$(NC)"
	@kubectl get statefulsets -n $(NAMESPACE_SCANNING)
	@echo ""
	@echo -e "$(YELLOW)Jobs:$(NC)"
	@kubectl get jobs -n $(NAMESPACE_JOBS) --no-headers | tail -5
	@echo ""
	@echo -e "$(YELLOW)Services:$(NC)"
	@kubectl get svc -n $(NAMESPACE_SCANNING)

.PHONY: logs
logs: ## Show logs (COMPONENT=orchestrator|scanner|defectdojo)
	@if [ -z "$(COMPONENT)" ]; then \
		kubectl logs -n $(NAMESPACE_SCANNING) -l app=scan-orchestrator --tail=100 -f; \
	else \
		kubectl logs -n $(NAMESPACE_SCANNING) -l app=$(COMPONENT) --tail=100 -f; \
	fi

.PHONY: backup
backup: ## Create backup
	@echo -e "$(BLUE)Creating backup...$(NC)"
	@./scripts/backup-restore.sh backup --type full --dest local
	@echo -e "$(GREEN)✓ Backup created$(NC)"

.PHONY: restore
restore: ## Restore from backup (BACKUP_FILE=<file>)
	@if [ -z "$(BACKUP_FILE)" ]; then \
		echo -e "$(RED)Error: BACKUP_FILE variable not set$(NC)"; \
		exit 1; \
	fi
	@echo -e "$(YELLOW)⚠ Warning: This will restore from backup$(NC)"
	@./scripts/backup-restore.sh restore --file $(BACKUP_FILE)

##@ Testing

.PHONY: test
test: test-unit test-integration ## Run all tests

.PHONY: test-unit
test-unit: ## Run unit tests
	@echo -e "$(BLUE)Running unit tests...$(NC)"
	@cd src/orchestrator && go test -v -cover ./...
	@echo -e "$(GREEN)✓ Unit tests passed$(NC)"

.PHONY: test-integration
test-integration: ## Run integration tests
	@echo -e "$(BLUE)Running integration tests...$(NC)"
	@docker-compose -f docker-compose.test.yml up --abort-on-container-exit
	@echo -e "$(GREEN)✓ Integration tests passed$(NC)"

.PHONY: test-smoke
test-smoke: ## Run smoke tests
	@echo -e "$(BLUE)Running smoke tests...$(NC)"
	@curl -f http://localhost:8080/health || exit 1
	@curl -f http://localhost:8090/api/v2/test/ || exit 1
	@echo -e "$(GREEN)✓ Smoke tests passed$(NC)"

.PHONY: lint
lint: ## Run linters
	@echo -e "$(BLUE)Running linters...$(NC)"
	@golangci-lint run ./...
	@yamllint -c .yamllint kubernetes/
	@shellcheck scripts/*.sh
	@echo -e "$(GREEN)✓ Linting passed$(NC)"

##@ Maintenance

.PHONY: update-scanners
update-scanners: ## Update scanner databases
	@echo -e "$(BLUE)Updating scanner databases...$(NC)"
	@kubectl exec -n $(NAMESPACE_SCANNING) trivy-0 -- trivy image --download-db-only
	@kubectl exec -n $(NAMESPACE_SCANNING) grype-0 -- grype db update
	@kubectl exec -n $(NAMESPACE_SCANNING) nuclei-0 -- nuclei -update-templates
	@echo -e "$(GREEN)✓ Scanner databases updated$(NC)"

.PHONY: cleanup
cleanup: ## Clean up completed jobs
	@echo -e "$(BLUE)Cleaning up completed jobs...$(NC)"
	@kubectl delete jobs -n $(NAMESPACE_JOBS) --field-selector status.successful=1
	@kubectl delete jobs -n $(NAMESPACE_JOBS) --field-selector status.successful=0
	@echo -e "$(GREEN)✓ Cleanup complete$(NC)"

.PHONY: rotate-secrets
rotate-secrets: ## Rotate secrets
	@echo -e "$(BLUE)Rotating secrets...$(NC)"
	@kubectl delete secret -n $(NAMESPACE_SCANNING) postgres-credentials || true
	@kubectl delete secret -n $(NAMESPACE_SCANNING) redis-credentials || true
	@$(MAKE) deploy-infrastructure
	@echo -e "$(GREEN)✓ Secrets rotated$(NC)"

##@ Terraform

.PHONY: tf-init
tf-init: ## Initialize Terraform
	@echo -e "$(BLUE)Initializing Terraform...$(NC)"
	@cd terraform && terraform init
	@echo -e "$(GREEN)✓ Terraform initialized$(NC)"

.PHONY: tf-plan
tf-plan: ## Plan Terraform changes
	@echo -e "$(BLUE)Planning Terraform changes...$(NC)"
	@cd terraform && terraform plan -out=tfplan
	@echo -e "$(GREEN)✓ Terraform plan created$(NC)"

.PHONY: tf-apply
tf-apply: ## Apply Terraform changes
	@echo -e "$(BLUE)Applying Terraform changes...$(NC)"
	@cd terraform && terraform apply tfplan
	@echo -e "$(GREEN)✓ Terraform changes applied$(NC)"

.PHONY: tf-destroy
tf-destroy: ## Destroy Terraform resources
	@echo -e "$(YELLOW)⚠ Warning: This will destroy all Terraform-managed resources!$(NC)"
	@read -p "Are you sure? (y/N): " confirm && [ "$$confirm" = "y" ] || exit 1
	@cd terraform && terraform destroy -auto-approve
	@echo -e "$(GREEN)✓ Terraform resources destroyed$(NC)"

##@ Ansible

.PHONY: ansible-deploy
ansible-deploy: ## Deploy with Ansible
	@echo -e "$(BLUE)Deploying with Ansible...$(NC)"
	@cd ansible && ansible-playbook -i inventory/production playbooks/deploy-scanner.yml
	@echo -e "$(GREEN)✓ Ansible deployment complete$(NC)"

.PHONY: ansible-check
ansible-check: ## Check Ansible playbook
	@echo -e "$(BLUE)Checking Ansible playbook...$(NC)"
	@cd ansible && ansible-playbook -i inventory/production playbooks/deploy-scanner.yml --check
	@echo -e "$(GREEN)✓ Ansible check complete$(NC)"

##@ Troubleshooting

.PHONY: debug
debug: ## Enable debug mode
	@echo -e "$(BLUE)Enabling debug mode...$(NC)"
	@kubectl set env deployment/scan-orchestrator -n $(NAMESPACE_SCANNING) LOG_LEVEL=DEBUG
	@echo -e "$(GREEN)✓ Debug mode enabled$(NC)"

.PHONY: port-forward
port-forward: ## Port forward services
	@echo -e "$(BLUE)Setting up port forwards...$(NC)"
	@echo -e "$(YELLOW)Orchestrator on :8080$(NC)"
	@kubectl port-forward -n $(NAMESPACE_SCANNING) svc/scan-orchestrator-service 8080:8080 &
	@echo -e "$(YELLOW)DefectDojo on :8090$(NC)"
	@kubectl port-forward -n $(NAMESPACE_DOJO) svc/defectdojo-django 8090:8080 &
	@echo -e "$(YELLOW)Grafana on :3000$(NC)"
	@kubectl port-forward -n $(NAMESPACE_MONITORING) svc/kube-prometheus-stack-grafana 3000:80 &
	@echo -e "$(GREEN)✓ Port forwards established$(NC)"

.PHONY: diagnose
diagnose: ## Run diagnostic checks
	@echo -e "$(BLUE)Running diagnostics...$(NC)"
	@./scripts/diagnose.sh
	@echo -e "$(GREEN)✓ Diagnostics complete$(NC)"

##@ Cleanup

.PHONY: uninstall
uninstall: ## Uninstall all components
	@echo -e "$(YELLOW)⚠ Warning: This will uninstall all components!$(NC)"
	@read -p "Are you sure? (y/N): " confirm && [ "$$confirm" = "y" ] || exit 1
	@helm uninstall vuln-scanner -n $(NAMESPACE_SCANNING) || true
	@helm uninstall defectdojo -n $(NAMESPACE_DOJO) || true
	@helm uninstall prometheus -n $(NAMESPACE_MONITORING) || true
	@kubectl delete namespace $(NAMESPACE_SCANNING) $(NAMESPACE_DOJO) $(NAMESPACE_MONITORING) $(NAMESPACE_JOBS)
	@echo -e "$(GREEN)✓ Uninstall complete$(NC)"

.PHONY: clean
clean: ## Clean build artifacts
	@echo -e "$(BLUE)Cleaning build artifacts...$(NC)"
	@rm -rf dist/ build/ *.egg-info .coverage htmlcov/
	@find . -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null || true
	@find . -type f -name "*.pyc" -delete
	@docker system prune -f
	@echo -e "$(GREEN)✓ Clean complete$(NC)"

# Hidden targets for CI/CD
.PHONY: ci-test
ci-test: lint test

.PHONY: ci-build
ci-build: build push

.PHONY: ci-deploy
ci-deploy: deploy test-smoke