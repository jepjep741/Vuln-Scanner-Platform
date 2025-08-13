FROM aquasec/trivy:latest

# Install additional tools
RUN apk add --no-cache curl jq

# Create directories for cache and results
RUN mkdir -p /tmp/trivy-cache /output && \
    chmod 777 /tmp/trivy-cache /output

# Copy custom configuration
COPY configs/trivy-config.yaml /etc/trivy/config.yaml

# Download vulnerability database for offline mode
RUN trivy image --download-db-only && \
    trivy image --download-java-db-only

# Set environment variables
ENV TRIVY_CACHE_DIR=/tmp/trivy-cache
ENV TRIVY_QUIET=true
ENV TRIVY_NO_PROGRESS=true
ENV TRIVY_FORMAT=json

# Volume for cache persistence
VOLUME ["/tmp/trivy-cache", "/output"]

# Default command
ENTRYPOINT ["trivy"]
CMD ["--help"]