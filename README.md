# Flask + MongoDB on Minikube (Kubernetes)

A Python Flask REST API connected to an authenticated, persistent MongoDB database running on a local Minikube cluster with Horizontal Pod Autoscaling (HPA), internal DNS, and resource requests/limits.

## Architecture

```text
Your Machine (PowerShell / Browser)
        │
        │  minikube service flask-service --url
        ▼
  flask-service (NodePort, 80:30080 -> 5000)
        │
        ▼
  flask-app Deployment (2 to 5 replicas via flask-hpa @ 70% CPU)
        │  Reads MONGODB_URI from mongodb-secret
        │  Resolves mongodb-0.mongodb-service.default.svc.cluster.local
        ▼
  mongodb-service (Headless Service, clusterIP: None, internal only)
        │
        ▼
  mongodb StatefulSet (mongodb-0, mongo:7.0, --auth)
        │  Mounts /data/db
        ▼
  mongodb-pvc ──► mongodb-pv (1Gi, ReadWriteOnce, Retain, /data/mongodb)
```

## Project Structure

```text
.
├── app.py                        # Flask application (/, /data GET & POST)
├── requirements.txt              # Pinned Python dependencies
├── Dockerfile                    # Production container image (Python 3.12 + Gunicorn)
├── .dockerignore                 # Excludes local/dev files from image builds
├── k8s/
│   ├── mongodb-secret.yaml       # Credentials and MONGODB_URI
│   ├── mongodb-pv-pvc.yaml       # PersistentVolume & PersistentVolumeClaim
│   ├── mongodb-service.yaml      # Headless internal-only Service for MongoDB
│   ├── mongodb-statefulset.yaml  # Authenticated MongoDB 7.0 StatefulSet
│   ├── flask-deployment.yaml     # Flask Deployment (2 replicas, probes, limits)
│   ├── flask-service.yaml        # NodePort Service exposing Flask locally
│   └── flask-hpa.yaml            # HPA (2–5 replicas, 70% CPU target)
└── README.md
```

## Versions & Compatibility

| Component | Version | Notes |
|---|---|---|
| Python (local / image) | `3.12.3` / `python:3.12-slim` | Slim image keeps footprint small |
| Flask | `3.1.0` | Compatible with Python 3.12 |
| Gunicorn | `23.0.0` | Production WSGI server (2 workers) |
| PyMongo | `4.10.1` | Fully compatible with MongoDB 4.0–8.0 |
| MongoDB | `mongo:7.0` | Pinned major/minor version (avoids `mongo:latest` surprises) |
| Docker / Minikube / Kubernetes | `29.10.1` / `v1.39.0` / `v1.37.0` | Tested on Windows 11 with Docker Desktop |
| metrics-server | `v0.9.0` | Required for CPU-based HPA |

> **Why not the starter PDF's `pymongo==3.12.0` + `mongo:latest`?**  
> `pymongo 3.12.0` only supports MongoDB up to 5.0 and breaks with newer `mongo:latest` releases. Pairing `pymongo==4.10.1` with `mongo:7.0` avoids protocol incompatibilities and unexpected upgrades.

---

## 1. Build and Push the Docker Image

Replace `varunakumari` with your own Docker Hub username if deploying under a different account.

```powershell
# Build the image (versioned tag instead of :latest)
docker build -t varunakumari/flask-mongodb-app:1.0 .

# Log in to Docker Hub (use a Personal Access Token if 2FA is enabled)
docker login -u varunakumari

# Push the image
docker push varunakumari/flask-mongodb-app:1.0

# Verify the image is available remotely
docker manifest inspect varunakumari/flask-mongodb-app:1.0
```

Built image summary: `205MB` disk usage (`49.1MB` compressed), digest `sha256:b378a8e8fec34cd2487796213b4578490ff98941ea8c90ac771a7aa7aa383875`.

---

## 2. Deploy to Minikube

### Step 1: Start Minikube and enable `metrics-server`

```powershell
minikube start --driver=docker --cpus=2 --memory=2500
minikube addons enable metrics-server
```

*(If an existing Minikube profile already exists, Minikube reuses it and prints a notice that memory cannot be changed without deleting the profile first.)*

Verify the cluster and system pods:

```powershell
minikube status
kubectl get nodes
kubectl get pods -n kube-system
```

### Step 2: Deploy MongoDB

```powershell
kubectl apply -f k8s/mongodb-secret.yaml -f k8s/mongodb-pv-pvc.yaml -f k8s/mongodb-service.yaml -f k8s/mongodb-statefulset.yaml
kubectl rollout status statefulset/mongodb --timeout=180s
```

Verify Secret, PV, PVC, Service, and pod:

```powershell
kubectl get secret mongodb-secret
kubectl get pv,pvc,svc,statefulset,pods
kubectl top nodes
```

### Step 3: Deploy Flask, Service, and HPA

```powershell
kubectl apply -f k8s/flask-deployment.yaml -f k8s/flask-service.yaml -f k8s/flask-hpa.yaml
kubectl rollout status deployment/flask-app --timeout=180s
```

Verify everything is running (wait ~30–60 seconds if `flask-hpa` initially displays `cpu: <unknown>/70%`):

```powershell
kubectl get deployment,pods,svc,hpa
```

### Step 4: Access Flask from your machine

On Windows with Docker Desktop, keep this running in a separate PowerShell window:

```powershell
minikube service flask-service --url
```

Copy the printed URL (for example `http://127.0.0.1:55136`) and test the endpoints:

```powershell
$URL = "http://127.0.0.1:<PORT>"
Invoke-RestMethod -Method GET -Uri "$URL/"
Invoke-RestMethod -Method POST -Uri "$URL/data" -ContentType "application/json" -Body '{"name":"alice","role":"learner"}'
curl.exe -s "$URL/data"
```

---

## 3. How Kubernetes DNS Works Between Pods

Every Kubernetes cluster runs an internal DNS server called **CoreDNS** (seen running in `kube-system` as `coredns-...`).

1. **Cluster-internal Service DNS format**  
   `<service-name>.<namespace>.svc.cluster.local`
   - Short form (within the same namespace): `flask-service` or `mongodb-service`.
   - Full form (works across any namespace): `mongodb-service.default.svc.cluster.local`.

2. **Stable per-pod DNS for StatefulSets + Headless Services**  
   Because `mongodb-service` sets `clusterIP: None` (a **headless Service**), CoreDNS does **not** return a single virtual ClusterIP. Instead, it creates a direct DNS `A` record for each StatefulSet pod in the format:
   `<pod-name>.<service-name>.<namespace>.svc.cluster.local`

   In this project, Flask connects to:
   ```text
   mongodb://admin:<password>@mongodb-0.mongodb-service.default.svc.cluster.local:27017/flask_db?authSource=admin
   ```

3. **Step-by-step lookup when Flask runs a query**
   - Flask reads `MONGODB_URI` from its environment (injected from `mongodb-secret`).
   - Inside the Flask pod, `/etc/resolv.conf` points to CoreDNS.
   - CoreDNS resolves `mongodb-0.mongodb-service.default.svc.cluster.local` directly to the current IP address of pod `mongodb-0`.
   - Even if `mongodb-0` is deleted and recreated with a **new IP address**, CoreDNS automatically updates the record so Flask reconnects without any config change or pod restart.
   - The `?authSource=admin` parameter tells MongoDB to authenticate the user against the `admin` database (where `MONGO_INITDB_ROOT_USERNAME` is created) while reading/writing documents in `flask_db`.

Similarly, during the autoscaling test, the temporary `busybox` pod reached Flask using just `http://flask-service/`, which CoreDNS resolved to `flask-service`'s ClusterIP (`10.97.6.107`), load-balancing across all healthy Flask pods.

---

## 4. Resource Requests and Limits

Both Flask and MongoDB containers use the same configuration:

```yaml
resources:
  requests:
    cpu: "200m"
    memory: "250M"
  limits:
    cpu: "500m"
    memory: "500M"
```

| Setting | Meaning | What happens when exceeded? |
|---|---|---|
| **CPU request** (`200m` = 0.2 core) | Guaranteed CPU used by the scheduler to pick a node. Also the **denominator for HPA CPU%**. | Not a hard cap — container can burst up to its limit if the node has free CPU. |
| **Memory request** (`250M`) | Guaranteed RAM reserved for scheduling decisions. | Container can use more memory up to its limit. |
| **CPU limit** (`500m` = 0.5 core) | Hard ceiling on CPU time. | Container is **throttled** (slowed down, **not** killed). |
| **Memory limit** (`500M`) | Hard ceiling on RAM. | Container is terminated with **`OOMKilled`** (exit code `137`) and restarted. |

**Why this matters for HPA:**  
HPA calculates CPU utilization as a percentage of **`requests.cpu`**, not `limits.cpu` or the whole node's CPU. With `requests.cpu: 200m` and target `70%`, HPA begins scaling up when average CPU usage per Flask pod exceeds `0.70 × 200m = 140m`.

---

## 5. Design Choices & Alternatives Rejected

| Area | Choice Made | Alternative(s) Considered | Why Rejected |
|---|---|---|---|
| **Flask workload** | `Deployment` (min 2 replicas) | `StatefulSet` | Flask is stateless; pods are interchangeable and don't need sticky identities or per-pod storage. |
| **MongoDB workload** | `StatefulSet` (`mongo:7.0`, `--auth`) | `Deployment` | Databases need stable pod identity (`mongodb-0`), predictable DNS names, and orderly volume attachment. |
| **MongoDB storage** | Explicit `PV` + `PVC` (`manual`, `Retain`, `/data/mongodb`) | `emptyDir`, dynamic provisioning only | `emptyDir` loses all data when a pod dies; explicit `PV`/`PVC` satisfies the requirement directly and `Retain` protects data from accidental PVC deletion. *(For multi-replica MongoDB in production, use `volumeClaimTemplates` with a replica set.)* |
| **Credentials** | Kubernetes `Secret` (`stringData`) | Plain env vars in Deployment YAML, ConfigMap | Secrets keep credentials decoupled from app manifests and base64-encoded at rest in etcd (ConfigMaps are for non-sensitive config). *(Note: in production, avoid committing Secret files with real passwords to Git — use Sealed Secrets, SOPS, or External Secrets.)* |
| **MongoDB Service** | Headless `Service` (`clusterIP: None`) | `NodePort` / `LoadBalancer` | Databases must never be exposed outside the cluster; headless Service keeps access internal and enables stable per-pod DNS. |
| **Flask Service** | `NodePort` (`80:30080`) | `ClusterIP` only, `LoadBalancer` | `ClusterIP` is not reachable from the host without port-forwarding; `LoadBalancer` stays `<pending>` on Minikube unless `minikube tunnel` runs continuously. |
| **App server** | `gunicorn --workers 2` | Flask built-in `app.run()` | Flask's dev server is single-process and not designed for production traffic or concurrent load. |
| **MongoDB readiness probe** | `tcpSocket` on port `27017` | `exec` running `mongosh` ping | Spawning Node/V8-based `mongosh` every 10s uses significant extra RAM/CPU inside a `500M` limit. |
| **HPA API** | `autoscaling/v2` (`min: 2, max: 5, 70% CPU`) | Manual scaling / `autoscaling/v1` | `autoscaling/v2` is the current standard and supports richer metric definitions. |

---

## 6. Test Scenarios & Actual Results

All tests below were executed directly against the Minikube cluster (`default` namespace).

### A. Initial Health & HPA Readiness

- **Command:** `kubectl get deployment,pods,svc,hpa` and `kubectl top nodes`
- **Result:**
  - `deployment.apps/flask-app`: `2/2` Ready
  - `statefulset.apps/mongodb`: `1/1` Ready (`pod/mongodb-0`, `0` restarts)
  - `persistentvolume/mongodb-pv` & `persistentvolumeclaim/mongodb-pvc`: `Bound` (`1Gi`, `RWO`, `Retain`, `manual`)
  - `service/mongodb-service`: `ClusterIP None` (`27017/TCP`)
  - `service/flask-service`: `NodePort` (`80:30080/TCP`)
  - Node usage (`kubectl top nodes`): `437m` CPU (`3%`), `725Mi` memory (`19%`)
  - `flask-hpa` initially showed `cpu: <unknown>/70%` at `36s` age (expected until `metrics-server` completed its first scrape), then reported `cpu: 1%/70%`.

### B. Flask Endpoints & MongoDB Authentication

- **Endpoints tested** (via Minikube tunnel URL `http://127.0.0.1:55136`):
  - `GET /` → `Welcome to the Flask app! The current time is: 2026-12-29 09:52:41.662087`
  - `POST /data` with `{"name":"alice","role":"learner"}` → `{"status": "Data inserted"}`
  - `GET /data` → returned `[{"name": "alice", "role": "learner"}]` (with `_id` omitted).
- **Unauthenticated access test:**
  ```powershell
  kubectl exec mongodb-0 -- mongosh --quiet --eval "db.getSiblingDB('flask_db').data.find().toArray()"
  ```
  - **Result:** **PASS (rejected as expected)**
    ```text
    MongoServerError: Command find requires authentication
    command terminated with exit code 1
    ```
- **Authenticated access test:**
  ```powershell
  kubectl exec mongodb-0 -- mongosh -u admin -p changeMeStrongPass123 --authenticationDatabase admin --quiet --eval "db.getSiblingDB('flask_db').data.find().toArray()"
  ```
  - **Result:** **PASS**
    ```text
    [
      {
        _id: ObjectId('6b3382e9f0beecf67cd568c0'),
        name: 'alice',
        role: 'learner'
      }
    ]
    ```

### C. Data Persistence Test

1. Inserted a second record: `POST /data` with `{"name":"bob","test":"persistence"}` → `{"status": "Data inserted"}`.
2. Deleted the database pod: `kubectl delete pod mongodb-0`.
3. Waited for StatefulSet recovery: `kubectl rollout status statefulset/mongodb --timeout=180s`.
4. Checked the new pod (`AGE: 11s`, `1/1 Running`, `0` restarts) and fetched `GET /data`:
   ```powershell
   curl.exe -s "$URL/data"
   ```
- **Result:** **PASS**
  ```json
  [{"name":"alice","role":"learner"},{"name":"bob","test":"persistence"}]
  ```
  Both records survived pod deletion and recreation, and `_id` remained excluded from the API response.

### D. Autoscaling (HPA) Under Load

Ran a temporary `busybox:1.36` pod inside the cluster sending 6 parallel HTTP request loops to `http://flask-service/`:

```powershell
kubectl run load-generator --image=busybox:1.36 --restart=Never -- /bin/sh -c "for i in 1 2 3 4 5 6; do (while true; do wget -q -O- http://flask-service/ > /dev/null; done) & done; wait"
```

Observed `kubectl get hpa flask-hpa --no-headers` every 15 seconds for 3 minutes:

| Check | Time | CPU / Target | Min | Max | Replicas |
|---|---|---|---|---|---|
| 1 | `15:26:45` | `1%/70%` | 2 | 5 | 2 |
| 2 | `15:27:01` | `1%/70%` | 2 | 5 | 2 |
| 3 | `15:27:16` | `1%/70%` | 2 | 5 | 2 |
| 4 | `15:27:31` | `1%/70%` | 2 | 5 | 2 |
| 5 | `15:27:47` | `53%/70%` | 2 | 5 | 2 |
| 6 | `15:28:02` | `53%/70%` | 2 | 5 | 2 |
| 7 | `15:28:17` | `53%/70%` | 2 | 5 | 2 |
| 8 | `15:28:32` | `53%/70%` | 2 | 5 | 2 |
| 9 | `15:28:48` | `96%/70%` | 2 | 5 | 2 |
| 10 | `15:29:03` | `96%/70%` | 2 | 5 | **3** |
| 11 | `15:29:18` | `96%/70%` | 2 | 5 | **3** |
| 12 | `15:29:33` | `96%/70%` | 2 | 5 | **3** |

Scaled Flask pods observed immediately after check 12:

```text
NAME                         READY   STATUS    RESTARTS   AGE
flask-app-6bddd584b5-dssmn   1/1     Running   0          12m
flask-app-6bddd584b5-tl894   1/1     Running   0          66s
flask-app-6bddd584b5-w956f   1/1     Running   0          12m
```

- **Result:** **PASS** — Once CPU crossed `70%` (`96%/70%`), HPA scaled `flask-app` from `2` to `3` replicas, matching Kubernetes' exact scaling formula: `ceil(2 × (96 / 70)) = ceil(2.74) = 3`.
- Cleaned up load generator: `kubectl delete pod load-generator`. *(By default, HPA waits ~5 minutes of low CPU before scaling back down to 2 replicas to avoid flapping.)*

### Issues / Observations Encountered

1. **PowerShell `curl` & `ConvertTo-Json` quirks:** On Windows PowerShell 5.1, `curl` is an alias for `Invoke-WebRequest`, and `ConvertTo-Json` wraps a single-element array returned by `Invoke-RestMethod` as `{"value": [...], "Count": 1}`. Using `Invoke-RestMethod` for `POST` and `curl.exe` for raw `GET` avoided quote-escaping issues and displayed the exact JSON array.
2. **Existing Minikube profile memory:** Running `minikube start --memory=2500` printed a warning because a profile already existed; Minikube reused it cleanly (the node already had sufficient CPU/RAM: `3%` CPU and `19%` RAM used at idle).
3. **Initial `<unknown>/70%` HPA reading:** Expected for ~30–60 seconds while `metrics-server` completes its first collection cycle.

---

## 7. Cleanup

To remove the application resources from Minikube:

```powershell
kubectl delete -f k8s/
```

*(Because `mongodb-pv` uses `persistentVolumeReclaimPolicy: Retain`, data in `/data/mongodb` on the Minikube node is preserved unless you manually delete it.)*
