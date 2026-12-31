# Kubernetes (local kind cluster)

RelayBeacon runs as 2 replicas behind a Service, with a CPU-based HPA,
health probes on `/health`, a ConfigMap for settings and a Secret for
the webhook HMAC secret. The same image that runs on EC2 runs here
unchanged; the service is stateless, so replicas need no coordination.

## Prerequisites

- Docker, `kubectl`, and `kind` installed
- The image available to the cluster, either:
  - pulled from GHCR (`ghcr.io/showrav13/relaybeacon:v1.0.0`, package
    set to public), or
  - built and loaded locally:

    ```bash
    docker build -t ghcr.io/showrav13/relaybeacon:v1.0.0 .
    kind load docker-image ghcr.io/showrav13/relaybeacon:v1.0.0 --name relaybeacon
    ```

## 1. Create the cluster

```bash
kind create cluster --name relaybeacon --config k8s/kind-config.yaml
kubectl cluster-info --context kind-relaybeacon
```

## 2. Install metrics-server (required for the HPA)

The HPA reads CPU usage from metrics-server. A stock kind cluster does
not include it, and without it `kubectl get hpa` shows `<unknown>`:

```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
# kind's kubelet uses a self-signed certificate, so metrics-server
# needs this extra argument locally (never in production):
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deployment/metrics-server
```

## 3. Create the Secret and deploy

The webhook secret is never committed to git. Create it directly:

```bash
kubectl create namespace relaybeacon --dry-run=client -o yaml | kubectl apply -f -
kubectl -n relaybeacon create secret generic relaybeacon-secrets \
  --from-literal=WEBHOOK_SECRET='<a-real-secret>'

kubectl apply -k k8s/
kubectl -n relaybeacon rollout status deployment/relaybeacon
kubectl -n relaybeacon get pods,svc,hpa
```

`k8s/secret.example.yaml` only documents the expected shape; it is not
applied by Kustomize.

## 4. Reach the service

Port-forward (always works, no ingress controller needed):

```bash
kubectl -n relaybeacon port-forward svc/relaybeacon 8080:80
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```

Or through Ingress: install ingress-nginx for kind, add
`127.0.0.1 relaybeacon.local` to your hosts file, then
`curl http://relaybeacon.local:8080/health` (the kind config maps host
port 8080 to the ingress controller).

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml
kubectl -n ingress-nginx rollout status deployment/ingress-nginx-controller
```

## 5. Zero-downtime rolling update, then rollback

The Deployment uses `maxUnavailable: 0` and `maxSurge: 1`, so a new pod
must pass its readiness probe before an old pod is removed.

Terminal 1 - keep hitting the service during the update:

```bash
kubectl -n relaybeacon port-forward svc/relaybeacon 8080:80 &
while true; do curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/health; sleep 0.5; done
```

Terminal 2 - roll out a new image tag (use a real published tag), watch
it, then undo it:

```bash
kubectl -n relaybeacon set image deployment/relaybeacon \
  app=ghcr.io/showrav13/relaybeacon:sha-<new-commit-sha>
kubectl -n relaybeacon rollout status deployment/relaybeacon
kubectl -n relaybeacon get pods -w        # new pods become Ready before old ones terminate

kubectl -n relaybeacon rollout history deployment/relaybeacon
kubectl -n relaybeacon rollout undo deployment/relaybeacon
kubectl -n relaybeacon rollout status deployment/relaybeacon
```

Expected result: the curl loop keeps printing `200` through both the
update and the undo, with no connection errors. Keep the terminal output
as evidence. `kubectl rollout restart deployment/relaybeacon` can stand
in for a new tag when demonstrating the mechanics, but a real tag change
is the honest version of the test.

## 6. Check the HPA

```bash
kubectl -n relaybeacon get hpa
kubectl -n relaybeacon top pods
```

Generate load (for example `hey` or `ab` against the port-forwarded
`/health`, or signed webhooks against `/webhooks/generic`) and watch
replicas scale between 2 and 5 as average CPU crosses 70% of the 100m
request. Scaling back down takes a few minutes by design.

## 7. Clean up

```bash
kind delete cluster --name relaybeacon
```

## What would change on production EKS

- **Ingress:** AWS Load Balancer Controller with an ALB, ACM certificate
  for TLS, and Route 53 DNS instead of ingress-nginx and a hosts entry.
- **Images:** pull from ECR (or keep GHCR) with IRSA-scoped permissions;
  pin by digest in production manifests.
- **Secrets:** External Secrets Operator or the AWS Secrets Manager CSI
  driver instead of a hand-created Secret; rotate the webhook secret.
- **Nodes and scaling:** managed node groups across multiple AZs with
  Cluster Autoscaler or Karpenter; pod disruption budgets so voluntary
  disruptions keep at least one replica available.
- **Observability:** Amazon Managed Service for Prometheus/Grafana or
  the same Prometheus/Loki stack in-cluster, plus CloudWatch Container
  Insights; alert routing through Alertmanager.
- **Policy and networking:** Pod Security Standards enforcement,
  NetworkPolicies (only the ingress controller may reach the pods),
  resource quotas per namespace, and image signature verification.
