# Pod Resource Resize In-Place Demo

This demo showcases OpenShift 4.20's ability to adjust pod resources (CPU and memory) without deleting and recreating pods.

## Feature Overview

The in-place pod resource resize feature allows you to:
- Update CPU and memory requests and limits on running pods
- Choose whether containers restart when resources change
- Apply changes without pod recreation (faster than rolling updates)

## Resize Policies

Containers can specify how they handle resource changes:

- **NotRequired**: Resources change without container restart (faster, maintains uptime)
- **RestartContainer**: Container restarts when resources change (ensures clean state)

## Prerequisites

```bash
# Set KUBECONFIG
export KUBECONFIG=$(pwd)/kubeconfig

# Verify cluster access
oc get nodes

# Verify the feature is available (check API version)
oc api-resources | grep pods
```

## Demo Steps

### 1. Deploy the Demo Resources

```bash
# Create namespace and all demo resources
oc apply -f 00-namespace.yaml
oc apply -f 01-pod-no-restart.yaml
oc apply -f 02-pod-restart-required.yaml
oc apply -f 03-deployment.yaml
oc apply -f 04-statefulset.yaml

# Wait for pods to be ready
oc wait --for=condition=Ready pod --all -n resize-demo --timeout=120s
```

### 2. Verify Initial State

```bash
# Check all pods
oc get pods -n resize-demo -o wide

# Check resource allocations
oc get pods -n resize-demo -o custom-columns=\
NAME:.metadata.name,\
CPU-REQ:.spec.containers[0].resources.requests.cpu,\
MEM-REQ:.spec.containers[0].resources.requests.memory,\
CPU-LIM:.spec.containers[0].resources.limits.cpu,\
MEM-LIM:.spec.containers[0].resources.limits.memory

# Check current resource status (allocated vs requested)
oc get pod resize-demo-no-restart -n resize-demo -o jsonpath='{.status.containerStatuses[0].resources}' | jq
```

### 3. Test Resize Without Restart (NotRequired Policy)

```bash
# Watch the pod logs to see if it restarts
oc logs -f resize-demo-no-restart -n resize-demo &
LOGS_PID=$!

# Note the current PID from logs
oc logs resize-demo-no-restart -n resize-demo | head -1

# Patch the pod to increase resources
oc patch pod resize-demo-no-restart -n resize-demo --type='json' -p='[
  {"op": "replace", "path": "/spec/containers/0/resources/requests/memory", "value": "128Mi"},
  {"op": "replace", "path": "/spec/containers/0/resources/requests/cpu", "value": "200m"},
  {"op": "replace", "path": "/spec/containers/0/resources/limits/memory", "value": "256Mi"},
  {"op": "replace", "path": "/spec/containers/0/resources/limits/cpu", "value": "400m"}
]'

# Watch the resize status
oc get pod resize-demo-no-restart -n resize-demo -w

# Check if resize completed (look for resize conditions)
oc describe pod resize-demo-no-restart -n resize-demo | grep -A 10 "Conditions:"

# Verify the PID hasn't changed (container didn't restart)
oc logs resize-demo-no-restart -n resize-demo | head -1

# Kill the background log watch
kill $LOGS_PID 2>/dev/null
```

### 4. Test Resize With Restart (RestartContainer Policy)

```bash
# Get the current restart count and start time
oc get pod resize-demo-restart -n resize-demo -o jsonpath='{.status.containerStatuses[0].restartCount}{"\n"}{.status.containerStatuses[0].state.running.startedAt}{"\n"}'

# Note the PID
oc logs resize-demo-restart -n resize-demo | head -1

# Patch the pod to change resources
oc patch pod resize-demo-restart -n resize-demo --type='json' -p='[
  {"op": "replace", "path": "/spec/containers/0/resources/requests/memory", "value": "128Mi"},
  {"op": "replace", "path": "/spec/containers/0/resources/limits/memory", "value": "256Mi"}
]'

# Watch the pod - you should see it restart
oc get pod resize-demo-restart -n resize-demo -w

# Verify restart count increased
oc get pod resize-demo-restart -n resize-demo -o jsonpath='{.status.containerStatuses[0].restartCount}{"\n"}'

# Verify new PID (container restarted)
oc logs resize-demo-restart -n resize-demo | head -1
```

### 5. Test Deployment Resize

```bash
# Check current deployment pods
oc get pods -n resize-demo -l app=resize-demo-deploy

# Patch the deployment (this will resize existing pods in place)
oc patch deployment resize-demo-deployment -n resize-demo --type='json' -p='[
  {"op": "replace", "path": "/spec/template/spec/containers/0/resources/requests/cpu", "value": "200m"},
  {"op": "replace", "path": "/spec/template/spec/containers/0/resources/limits/cpu", "value": "800m"}
]'

# Watch the deployment - note it doesn't create new pods, just resizes
oc get pods -n resize-demo -l app=resize-demo-deploy -w

# Check the updated resources
oc get pods -n resize-demo -l app=resize-demo-deploy -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].resources.requests.cpu}{"\t"}{.spec.containers[0].resources.limits.cpu}{"\n"}{end}'
```

### 6. Test StatefulSet Resize

```bash
# Get current StatefulSet pods
oc get pods -n resize-demo -l app=resize-demo-sts

# Patch the StatefulSet
oc patch statefulset resize-demo-sts -n resize-demo --type='json' -p='[
  {"op": "replace", "path": "/spec/template/spec/containers/0/resources/requests/memory", "value": "128Mi"},
  {"op": "replace", "path": "/spec/template/spec/containers/0/resources/limits/memory", "value": "256Mi"}
]'

# Watch the StatefulSet update
oc get pods -n resize-demo -l app=resize-demo-sts -w

# Verify resize on all pods
oc get pods -n resize-demo -l app=resize-demo-sts -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].resources.requests.memory}{"\t"}{.spec.containers[0].resources.limits.memory}{"\n"}{end}'
```

## Advanced Monitoring

### Check Resize Status Details

```bash
# Get detailed pod status including allocated resources
oc get pod resize-demo-no-restart -n resize-demo -o yaml | grep -A 20 "status:"

# Check for resize conditions
oc get pod resize-demo-no-restart -n resize-demo -o jsonpath='{.status.conditions[?(@.type=="Resize")]}'

# Compare requested vs allocated resources
oc describe pod resize-demo-no-restart -n resize-demo | grep -E "(Requests|Limits|Allocated):"
```

### Watch Resource Changes in Real-Time

```bash
# Watch all pods for resource changes
watch -n 2 'oc get pods -n resize-demo -o custom-columns=NAME:.metadata.name,CPU-REQ:.spec.containers[0].resources.requests.cpu,MEM-REQ:.spec.containers[0].resources.requests.memory,STATUS:.status.phase'
```

### Check Container Restarts

```bash
# List all pods with restart counts
oc get pods -n resize-demo -o custom-columns=NAME:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount,STARTED:.status.containerStatuses[0].state.running.startedAt
```

## Key Observations

1. **NotRequired Policy**: 
   - Resources change immediately
   - Container PID remains the same
   - No service interruption
   - Best for stateless workloads that can handle dynamic resources

2. **RestartContainer Policy**:
   - Container restarts after resource change
   - New PID assigned
   - Brief service interruption
   - Best for workloads that need clean initialization with new resources

3. **Mixed Policies**:
   - Different resources can have different policies
   - Example: CPU with NotRequired, Memory with RestartContainer

## Cleanup

```bash
# Delete all demo resources
oc delete -f 04-statefulset.yaml
oc delete -f 03-deployment.yaml
oc delete -f 02-pod-restart-required.yaml
oc delete -f 01-pod-no-restart.yaml
oc delete -f 00-namespace.yaml
```

## Troubleshooting

### Resize Not Working

```bash
# Check if the feature gate is enabled
oc get featuregate cluster -o yaml | grep -i resize

# Check kubelet configuration on nodes
oc debug node/hub-worker-0.hub.5g-deployment.lab -- chroot /host cat /etc/kubernetes/kubelet.conf | grep -i feature

# Check for events
oc get events -n resize-demo --sort-by='.lastTimestamp'
```

### Pod Stuck in Resizing

```bash
# Check pod conditions
oc get pod <pod-name> -n resize-demo -o jsonpath='{.status.conditions}' | jq

# Check if resources are available on node
oc describe node <node-name> | grep -A 10 "Allocated resources:"
```

## Additional Resources

- OpenShift 4.20 Documentation: Adjusting Pod Resources In Place
- Kubernetes Enhancement: In-place Update of Pod Resources
- Container Runtime Requirements for resize support
