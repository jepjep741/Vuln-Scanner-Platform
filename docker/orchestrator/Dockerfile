FROM golang:1.20-alpine AS builder

# Build arguments
ARG VERSION=dev
ARG BUILD_DATE
ARG GIT_COMMIT

# Install dependencies
RUN apk add --no-cache git ca-certificates tzdata

# Set working directory
WORKDIR /app

# Copy go mod files
COPY go.mod go.sum ./
RUN go mod download

# Copy source code
COPY src/orchestrator/ ./

# Build binary
RUN CGO_ENABLED=0 GOOS=linux go build \
    -ldflags="-w -s -X main.Version=${VERSION} -X main.BuildDate=${BUILD_DATE} -X main.GitCommit=${GIT_COMMIT}" \
    -o orchestrator ./cmd/orchestrator

# Final stage
FROM alpine:3.18

# Install runtime dependencies
RUN apk --no-cache add ca-certificates tzdata curl

# Create non-root user
RUN addgroup -g 1000 scanner && \
    adduser -D -u 1000 -G scanner scanner

# Copy binary from builder
COPY --from=builder /app/orchestrator /usr/local/bin/orchestrator

# Copy configuration files
COPY configs/orchestrator.yaml /etc/orchestrator/config.yaml

# Set ownership
RUN chown -R scanner:scanner /etc/orchestrator

# Switch to non-root user
USER scanner

# Expose ports
EXPOSE 8080 9090

# Health check
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD curl -f http://localhost:8080/health || exit 1

# Run orchestrator
ENTRYPOINT ["orchestrator"]
CMD ["--config", "/etc/orchestrator/config.yaml"]