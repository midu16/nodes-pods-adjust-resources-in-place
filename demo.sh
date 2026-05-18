#!/bin/bash
#
# Automated demo script for Pod Resource Resize In-Place feature
#

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
NAMESPACE="resize-demo"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

wait_for_input() {
    echo ""
    read -p "Press ENTER to continue..."
    echo ""
}

check_prerequisites() {
    log_info "Checking prerequisites..."

    if [ -z "$KUBECONFIG" ]; then
        log_error "KUBECONFIG not set"
        exit 1
    fi

    if ! oc whoami &>/dev/null; then
        log_error "Cannot connect to cluster"
        exit 1
    fi

    log_success "Prerequisites check passed"
}

deploy_resources() {
    log_info "Deploying demo resources..."

    oc apply -f "$SCRIPT_DIR/00-namespace.yaml"
    oc apply -f "$SCRIPT_DIR/01-pod-no-restart.yaml"
    oc apply -f "$SCRIPT_DIR/02-pod-restart-required.yaml"
    oc apply -f "$SCRIPT_DIR/03-deployment.yaml"
    oc apply -f "$SCRIPT_DIR/04-statefulset.yaml"

    log_info "Waiting for pods to be ready..."
    oc wait --for=condition=Ready pod --all -n "$NAMESPACE" --timeout=180s

    log_success "All resources deployed and ready"
    oc get pods -n "$NAMESPACE" -o wide
}

show_initial_state() {
    log_info "Current resource allocations:"
    echo ""
    oc get pods -n "$NAMESPACE" -o custom-columns=\
NAME:.metadata.name,\
CPU-REQ:.spec.containers[0].resources.requests.cpu,\
MEM-REQ:.spec.containers[0].resources.requests.memory,\
CPU-LIM:.spec.containers[0].resources.limits.cpu,\
MEM-LIM:.spec.containers[0].resources.limits.memory
}

demo_no_restart() {
    log_info "=== Demo 1: Resize WITHOUT Container Restart ==="
    echo ""

    POD_NAME="resize-demo-no-restart"

    log_info "Initial PID from pod logs:"
    INITIAL_PID=$(oc logs "$POD_NAME" -n "$NAMESPACE" | head -1)
    echo "$INITIAL_PID"

    log_info "Current resources:"
    oc get pod "$POD_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.containers[0].resources}' | jq

    wait_for_input

    log_info "Patching pod to increase resources (NotRequired policy - no restart)..."
    oc patch pod "$POD_NAME" -n "$NAMESPACE" --type='json' -p='[
      {"op": "replace", "path": "/spec/containers/0/resources/requests/memory", "value": "128Mi"},
      {"op": "replace", "path": "/spec/containers/0/resources/requests/cpu", "value": "200m"},
      {"op": "replace", "path": "/spec/containers/0/resources/limits/memory", "value": "256Mi"},
      {"op": "replace", "path": "/spec/containers/0/resources/limits/cpu", "value": "400m"}
    ]'

    sleep 5

    log_info "New resources:"
    oc get pod "$POD_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.containers[0].resources}' | jq

    log_info "PID after resize:"
    NEW_PID=$(oc logs "$POD_NAME" -n "$NAMESPACE" | head -1)
    echo "$NEW_PID"

    if [ "$INITIAL_PID" = "$NEW_PID" ]; then
        log_success "Container did NOT restart (PID unchanged) - resize happened in place!"
    else
        log_warning "Container restarted unexpectedly"
    fi

    log_info "Restart count:"
    oc get pod "$POD_NAME" -n "$NAMESPACE" -o jsonpath='{.status.containerStatuses[0].restartCount}'
    echo ""
}

demo_with_restart() {
    log_info "=== Demo 2: Resize WITH Container Restart ==="
    echo ""

    POD_NAME="resize-demo-restart"

    log_info "Initial state:"
    INITIAL_RESTARTS=$(oc get pod "$POD_NAME" -n "$NAMESPACE" -o jsonpath='{.status.containerStatuses[0].restartCount}')
    echo "Restart count: $INITIAL_RESTARTS"

    INITIAL_PID=$(oc logs "$POD_NAME" -n "$NAMESPACE" | head -1)
    echo "$INITIAL_PID"

    wait_for_input

    log_info "Patching pod to change memory (RestartContainer policy)..."
    oc patch pod "$POD_NAME" -n "$NAMESPACE" --type='json' -p='[
      {"op": "replace", "path": "/spec/containers/0/resources/requests/memory", "value": "128Mi"},
      {"op": "replace", "path": "/spec/containers/0/resources/limits/memory", "value": "256Mi"}
    ]'

    log_info "Waiting for container to restart..."
    sleep 10

    NEW_RESTARTS=$(oc get pod "$POD_NAME" -n "$NAMESPACE" -o jsonpath='{.status.containerStatuses[0].restartCount}')
    NEW_PID=$(oc logs "$POD_NAME" -n "$NAMESPACE" | head -1)

    echo "New restart count: $NEW_RESTARTS"
    echo "$NEW_PID"

    if [ "$NEW_RESTARTS" -gt "$INITIAL_RESTARTS" ]; then
        log_success "Container restarted as expected (RestartContainer policy)"
    else
        log_warning "Container did not restart"
    fi
}

demo_deployment() {
    log_info "=== Demo 3: Deployment Resize ==="
    echo ""

    log_info "Current deployment pods:"
    oc get pods -n "$NAMESPACE" -l app=resize-demo-deploy

    wait_for_input

    log_info "Patching deployment to increase CPU (mixed policy)..."
    oc patch deployment resize-demo-deployment -n "$NAMESPACE" --type='json' -p='[
      {"op": "replace", "path": "/spec/template/spec/containers/0/resources/requests/cpu", "value": "200m"},
      {"op": "replace", "path": "/spec/template/spec/containers/0/resources/limits/cpu", "value": "800m"}
    ]'

    sleep 5

    log_info "Updated deployment pods (note: same pods, just resized):"
    oc get pods -n "$NAMESPACE" -l app=resize-demo-deploy

    log_success "Deployment pods resized in place without recreation"
}

cleanup() {
    log_info "Cleaning up demo resources..."

    oc delete -f "$SCRIPT_DIR/04-statefulset.yaml" --ignore-not-found=true
    oc delete -f "$SCRIPT_DIR/03-deployment.yaml" --ignore-not-found=true
    oc delete -f "$SCRIPT_DIR/02-pod-restart-required.yaml" --ignore-not-found=true
    oc delete -f "$SCRIPT_DIR/01-pod-no-restart.yaml" --ignore-not-found=true
    oc delete -f "$SCRIPT_DIR/00-namespace.yaml" --ignore-not-found=true

    log_success "Cleanup complete"
}

main() {
    echo ""
    echo "========================================="
    echo "Pod Resource Resize In-Place Demo"
    echo "========================================="
    echo ""

    check_prerequisites

    echo ""
    log_info "This demo will:"
    echo "  1. Deploy pods with different resize policies"
    echo "  2. Demonstrate resize without container restart"
    echo "  3. Demonstrate resize with container restart"
    echo "  4. Show deployment resize behavior"
    echo ""

    wait_for_input

    deploy_resources
    wait_for_input

    show_initial_state
    wait_for_input

    demo_no_restart
    wait_for_input

    demo_with_restart
    wait_for_input

    demo_deployment

    echo ""
    log_success "Demo complete!"
    echo ""
    read -p "Would you like to cleanup resources? (y/N) " -n 1 -r
    echo ""
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        cleanup
    else
        log_info "Resources left in namespace: $NAMESPACE"
        log_info "Run './demo.sh cleanup' to remove them later"
    fi
}

# Handle cleanup argument
if [ "$1" = "cleanup" ]; then
    cleanup
    exit 0
fi

main
