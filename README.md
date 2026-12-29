# Flask + MongoDB on Minikube

A containerized Python Flask REST API backed by an authenticated, persistent MongoDB database running on a local Minikube (Kubernetes) cluster — complete with **Horizontal Pod Autoscaling (HPA)**, **CoreDNS inter-pod discovery**, **Kubernetes Secrets**, and **resource requests/limits**.

![Python](https://img.shields.io/badge/Python-3.12-blue)
![Flask](https://img.shields.io/badge/Flask-3.1.0-lightgrey)
![MongoDB](https://img.shields.io/badge/MongoDB-7.0-green)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.37.0-326CE5)
![Minikube](https://img.shields.io/badge/Minikube-v1.39.0-orange)

## Table of Contents

- [Architecture](#architecture)
- [API Endpoints](#api-endpoints)
- [Project Structure](#project-structure)
- [Versions & Compatibility](#versions--compatibility)
- [1. Build and Push the Docker Image](#1-build-and-push-the-docker-image)
- [2. Deploy to Minikube](#2-deploy-to-minikube)
- [3. How Kubernetes DNS Works Between Pods](#3-how-kubernetes-dns-works-between-pods)
- [4. Resource Requests and Limits](#4-resource-requests-and-limits)
- [5. Design Choices & Alternatives Rejected](#5-design-choices--alternatives-rejected)
- [6. Test Scenarios & Actual Results](#6-test-scenarios--actual-results)
- [7. Screenshots](#7-screenshots)
- [8. Troubleshooting](#8-troubleshooting)
- [9. Cleanup](#9-cleanup)

---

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
  mongodb-service (Headless Service, clusterIP: None — cluster-internal only)
        │
        ▼
  mongodb StatefulSet (mongodb-0, mongo:7.0, --auth)
        │  Mounts /data/db
        ▼
  mongodb-pvc ──► mongodb-pv (1Gi, ReadWriteOnce, Retain, /data/mongodb)
```

---

## API Endpoints

| Method | Path | Description | Sample Response | Status |
|---|---|---|---|---|
| `GET` | `/` | Welcome message with current date & time | `Welcome to the Flask app! The current time is: 2026-12-29 09:52:41.662087` | `200` |
| `POST` | `/data` | Inserts a JSON object into `flask_db.data` | `{"status": "Data inserted"}` | `201` / `400` |
| `GET` | `/data` | Returns all records from `flask_db.data` without `_id` | `[{"name":"alice","role":"learner"}]` | `200` |

---

## Project Structure

```text
flask-mongodb-app/
├── app.py                        # Flask API (/, /data GET & POST)
├── requirements.txt              # Pinned Python dependencies
├── Dockerfile                    # Slim Python 3.12 image running Gunicorn as non-root
├── .dockerignore                 # Excludes dev/local files from Docker builds
├── k8s/
│   ├── mongodb-secret.yaml       # MongoDB root credentials and MONGODB_URI
│   ├── mongodb-pv-pvc.yaml       # PersistentVolume & PersistentVolumeClaim
│   ├── mongodb-service.yaml      # Headless internal-only Service for MongoDB
│   ├── mongodb-statefulset.yaml  # Authenticated MongoDB 7.0 StatefulSet
│   ├── flask-deployment.yaml     # Flask Deployment (2 replicas, probes, resources)
│   ├── flask-service.yaml        # NodePort Service exposing Flask locally
│   └── flask-hpa.yaml            # HPA (2–5 replicas, 70% CPU target)
├── screenshots/                  # Verification screenshots
└── README.md
```

---

## Versions & Compatibility

| Component | Version | Notes |
|---|---|---|
| Python (local / container) | `3.12.3` / `python:3.12-slim` | Slim base image reduces size & attack surface |
| Flask | `3.1.0` | Compatible with Python 3.12 |
| Gunicorn | `23.0.0` | Production WSGI server (`2` workers) |
| PyMongo | `4.10.1` | Supports MongoDB 4.0–8.0 |
| MongoDB | `mongo:7.0` | Pinned version (avoids breaking `mongo:latest` shifts) |
| Docker / Minikube / Kubernetes | `29.10.1` / `v1.39.0` / `v1.37.0` | Tested on Windows 11 with Docker Desktop |
| `metrics-server` | `v0.9.0` | Required for CPU-based HPA |

> **Why not the starter PDF's `pymongo==3.12.0` + `mongo:latest`?**  
> `pymongo 3.12.0` only supports MongoDB up to 5.0 and breaks with newer `mongo:latest` releases. Older `Flask==2.0.2` / `Werkzeug==2.0.3` also have compatibility issues on Python 3.12. Pinning `Flask==3.1.0`, `pymongo==4.10.1`, and `mongo:7.0` keeps the whole stack compatible and reproducible.

---

## 1. Build and Push the Docker Image

If you use a different Docker Hub account, replace `varunakumari` below **and** update the `image:` field in `k8s/flask-deployment.yaml` to match.

```powershell
# Build the image (versioned tag instead of :latest)
docker build -t varunakumari/flask-mongodb-app:1.0 .

# Log in to Docker Hub (use a Personal Access Token if 2FA is enabled)
docker login -u varunakumari

# Push the image to Docker Hub
docker push varunakumari/flask-mongodb-app:1.0

# Confirm the image is published remotely
docker manifest inspect varunakumari/flask-mongodb-app:1.0
```

**Published image:** `varunakumari/flask-mongodb-app:1.0` — `205MB` disk usage (`49.1MB` compressed), digest `sha256:b378a8e8fec34cd2487796213b4578490ff98941ea8c90ac771a7aa7aa383875`.

---

## 2. Deploy to Minikube

### Prerequisites

Ensure **Docker Desktop** (running), **Minikube**, and **kubectl** are installed. Then clone the repository and move into it:

```powershell
git clone https://github.com/varunaKumari/flask-mongodb-app.git
cd flask-mongodb-app
```

### Step 1: Start Minikube and enable `metrics-server`

```powershell
minikube start --driver=docker --cpus=2 --memory=2500
minikube addons enable metrics-server
```

*(If a Minikube profile already exists, Minikube reuses it and prints a notice that memory cannot be changed without deleting the profile first.)*

Verify the cluster and system pods:

```powershell
minikube status
kubectl get nodes
kubectl get pods -n kube-system
```

### Step 2: Deploy MongoDB (Secret, PV/PVC, Service, StatefulSet)

```powershell
kubectl apply -f k8s/mongodb-secret.yaml -f k8s/mongodb-pv-pvc.yaml -f k8s/mongodb-service.yaml -f k8s/mongodb-statefulset.yaml
kubectl rollout status statefulset/mongodb --timeout=180s
```

Verify all MongoDB resources and node metrics:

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

Verify everything is running *(wait ~30–60s if `flask-hpa` briefly shows `cpu: <unknown>/70%`)*:

```powershell
kubectl get deployment,pods,svc,hpa
```

### Step 4: Expose and test Flask locally

On Windows with Docker Desktop, run this in a **separate PowerShell window** and leave it open:

```powershell
minikube service flask-service --url
```

Copy the printed URL (for example `http://127.0.0.1:55136`) and test the API:

```powershell
$URL = "http://127.0.0.1:<PORT>"
Invoke-RestMethod -Method GET -Uri "$URL/"
Invoke-RestMethod -Method POST -Uri "$URL/data" -ContentType "application/json" -Body '{"name":"alice","role":"learner"}'
curl.exe -s "$URL/data"
```

---

## 3. How Kubernetes DNS Works Between Pods

Every Kubernetes cluster runs an internal DNS server called **CoreDNS** (`coredns-...` in `kube-system`).

1. **Cluster-internal Service DNS format**  
   `<service-name>.<namespace>.svc.cluster.local`
   - Short form (same namespace): `flask-service`, `mongodb-service`
   - Full form (any namespace): `mongodb-service.default.svc.cluster.local`

2. **Stable per-pod DNS for StatefulSets + Headless Services**  
   Because `mongodb-service` sets `clusterIP: None` (a **headless Service**), CoreDNS does **not** return a virtual ClusterIP. Instead, it creates a direct DNS `A` record for each StatefulSet pod:
   ```text
   <pod-name>.<service-name>.<namespace>.svc.cluster.local
   ```
   Flask connects using:
   ```text
   mongodb://admin:<password>@mongodb-0.mongodb-service.default.svc.cluster.local:27017/flask_db?authSource=admin
   ```

3. **What happens during a database request**
   - Flask reads `MONGODB_URI` from its environment (injected via `secretKeyRef` from `mongodb-secret`).
   - Inside the Flask pod, `/etc/resolv.conf` points to CoreDNS.
   - CoreDNS resolves `mongodb-0.mongodb-service.default.svc.cluster.local` to the current IP of pod `mongodb-0`.
   - If `mongodb-0` is deleted and recreated with a **new IP**, CoreDNS updates the record automatically — Flask reconnects with zero config changes.
   - `?authSource=admin` tells MongoDB to verify credentials against the `admin` database (where `MONGO_INITDB_ROOT_USERNAME` is created) while reading/writing in `flask_db`.

Similarly, load-generator pods inside the cluster reached Flask at `http://flask-service/`, which CoreDNS resolved to `flask-service`'s ClusterIP (`10.97.6.107`), load-balancing traffic across all ready Flask pods.

---

## 4. Resource Requests and Limits

Both Flask and MongoDB containers define identical resource bounds:

```yaml
resources:
  requests:
    cpu: "200m"
    memory: "250M"
  limits:
    cpu: "500m"
    memory: "500M"
```

| Field | Meaning | When exceeded |
|---|---|---|
| **CPU request** (`200m` = 0.2 core) | Reserved for scheduling; also the **denominator for HPA CPU%** | Container can burst up to its CPU limit if the node has spare CPU |
| **Memory request** (`250M`) | Reserved for scheduling decisions | Container can use more RAM up to its memory limit |
| **CPU limit** (`500m` = 0.5 core) | Hard ceiling on CPU time | Container is **throttled** (slowed down, **not** killed) |
| **Memory limit** (`500M`) | Hard ceiling on RAM | Container is terminated with **`OOMKilled`** (exit code `137`) and restarted |

**Connection to HPA:**  
HPA measures CPU utilization relative to **`requests.cpu`**, not `limits.cpu`. With `requests.cpu: 200m` and target `70%`, HPA scales up once average CPU per Flask pod exceeds `0.70 × 200m = 140m`.

---

## 5. Design Choices & Alternatives Rejected

| Area | Choice Made | Alternative(s) Considered | Why Rejected |
|---|---|---|---|
| **Flask workload** | `Deployment` (min 2 replicas) | `StatefulSet` | Flask is stateless; pods are interchangeable and need neither sticky identities nor per-pod volumes. |
| **MongoDB workload** | `StatefulSet` (`mongo:7.0`, `--auth`) | `Deployment` | Databases need stable pod identity (`mongodb-0`), predictable DNS names, and orderly volume attachment. |
| **MongoDB storage** | Explicit `PV` + `PVC` (`manual`, `Retain`, `/data/mongodb`) | `emptyDir`, dynamic provisioning only | `emptyDir` loses all data when a pod dies; explicit `PV`/`PVC` fulfills the requirement directly and `Retain` protects data from accidental PVC deletion. *(For multi-replica MongoDB in production, use `volumeClaimTemplates` with a replica set.)* |
| **Credentials** | Kubernetes `Secret` (`stringData`) | Plain env vars in Deployment YAML, `ConfigMap` | Secrets keep credentials separate from app manifests and can be restricted with RBAC. Values are only base64-encoded, not encrypted, unless encryption at rest is enabled. ConfigMaps are meant for non-sensitive config. *(Note: in production, avoid committing Secret files with real passwords to Git — use Sealed Secrets, SOPS, or External Secrets.)* |
| **MongoDB Service** | Headless `Service` (`clusterIP: None`) | `NodePort` / `LoadBalancer` | Databases must remain reachable only inside the cluster; a headless Service keeps access internal and enables stable per-pod DNS. |
| **Flask Service** | `NodePort` (`80:30080`) | `ClusterIP` only, `LoadBalancer` | `ClusterIP` isn't reachable from the host without port-forwarding; `LoadBalancer` stays `<pending>` on Minikube unless `minikube tunnel` runs continuously. |
| **App server** | `gunicorn --workers 2` | Flask built-in `app.run()` | Flask's dev server is not designed for concurrent or production traffic. |
| **Container user** | Non-root `appuser` (UID `1000`) | Default `root` | Follows least-privilege container security practice. |
| **MongoDB readiness probe** | `tcpSocket` on port `27017` | `exec` running `mongosh` ping | Spawning Node/V8-based `mongosh` every 10s uses extra RAM/CPU inside a tight `500M` limit. |
| **HPA API** | `autoscaling/v2` (`min: 2, max: 5, 70% CPU`) | Manual scaling / `autoscaling/v1` | `autoscaling/v2` is the current Kubernetes standard and supports richer metric specifications. |

---

## 6. Test Scenarios & Actual Results

All tests below were run directly against the Minikube cluster (`default` namespace).

### Summary

| Test | Target | Result | Key Evidence |
|---|---|---|---|
| Cluster & HPA Health | All manifests | **PASS** | `flask-app` `2/2`, `mongodb-0` `1/1`, PV/PVC `Bound`, node `3%` CPU / `19%` RAM |
| API Endpoints | `GET /`, `POST /data`, `GET /data` | **PASS** | `201` insert, `200` JSON array returned without `_id` |
| MongoDB Authentication | `mongodb-0` (`--auth`) | **PASS** | Unauth query rejected (`requires authentication`); auth query returned document |
| Data Persistence | Delete `mongodb-0` + cluster restart | **PASS** | Both `alice` & `bob` records survived pod deletion **and** full Minikube stop/start |
| HPA Load Test (`/`) | `http://flask-service/` (6 loops) | **PASS** | CPU hit `96%/70%`; scaled `2 → 3` replicas |
| DB Load Test (`/data`) | `http://flask-service/data` (4 loops) | **PASS** | Flask hit `107%/70%`; scaled `2 → 4`; `mongodb-0` rose `27m → 137m` CPU, `0` new restarts |

### A. Initial Health & HPA Readiness

- `deployment.apps/flask-app`: `2/2` Ready
- `statefulset.apps/mongodb`: `1/1` Ready (`pod/mongodb-0`, `0` restarts)
- `persistentvolume/mongodb-pv` & `persistentvolumeclaim/mongodb-pvc`: `Bound` (`1Gi`, `RWO`, `Retain`, `manual`)
- `service/mongodb-service`: `ClusterIP None` (`27017/TCP`)
- `service/flask-service`: `NodePort` (`80:30080/TCP`)
- `kubectl top nodes`: `437m` CPU (`3%`), `725Mi` memory (`19%`)
- `flask-hpa`: initially `cpu: <unknown>/70%` at `36s` age, then reported `cpu: 1%/70%`.

### B. Flask Endpoints & MongoDB Authentication

Tested via Minikube tunnel URL `http://127.0.0.1:55136`:
- `GET /` → `Welcome to the Flask app! The current time is: 2026-12-29 09:52:41.662087`
- `POST /data` (`{"name":"alice","role":"learner"}`) → `{"status": "Data inserted"}`
- `GET /data` → `[{"name": "alice", "role": "learner"}]` (`_id` excluded)

**Unauthenticated access test (expected to fail):**
```powershell
kubectl exec mongodb-0 -- mongosh --quiet --eval "db.getSiblingDB('flask_db').data.find().toArray()"
```
```text
MongoServerError: Command find requires authentication
command terminated with exit code 1
```

**Authenticated access test (expected to succeed):**
```powershell
kubectl exec mongodb-0 -- mongosh -u admin -p changeMeStrongPass123 --authenticationDatabase admin --quiet --eval "db.getSiblingDB('flask_db').data.find().toArray()"
```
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
4. Confirmed the brand-new pod (`AGE: 11s`, `1/1 Running`, `0` restarts) and fetched `GET /data`:
   ```powershell
   curl.exe -s "$URL/data"
   ```
   ```json
   [{"name":"alice","role":"learner"},{"name":"bob","test":"persistence"}]
   ```
5. After stopping and restarting Minikube ~7 hours later, querying `mongodb-0` with `mongosh` confirmed both `alice` and `bob` records were still intact — proving `/data/mongodb` persists across both **pod deletion** and **cluster stop/start**.

### D. Autoscaling (HPA) Under Load — `GET /`

Ran a temporary `busybox:1.36` pod sending 6 parallel HTTP loops to `http://flask-service/`:

```powershell
kubectl run load-generator --image=busybox:1.36 --restart=Never -- /bin/sh -c "for i in 1 2 3 4 5 6; do (while true; do wget -q -O- http://flask-service/ > /dev/null; done) & done; wait"
```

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

Scaled Flask pods after Check 12:
```text
NAME                         READY   STATUS    RESTARTS   AGE
flask-app-6bddd584b5-dssmn   1/1     Running   0          12m
flask-app-6bddd584b5-tl894   1/1     Running   0          66s
flask-app-6bddd584b5-w956f   1/1     Running   0          12m
```

- **Scaling math:** `ceil(2 × (96 / 70)) = ceil(2.74) = 3` replicas.
- Cleaned up with `kubectl delete pod load-generator`. *(HPA scaled back down to 2 replicas after its cooldown period.)*

### E. Database-Backed Load Test — `GET /data`

Ran 4 parallel HTTP loops against `http://flask-service/data` (with the 2 small records `alice` and `bob` in `flask_db.data`) while monitoring both Flask pods and `mongodb-0`:

```powershell
kubectl run load-generator-db --image=busybox:1.36 --restart=Never -- /bin/sh -c "for i in 1 2 3 4; do (while true; do wget -q -O- http://flask-service/data > /dev/null; done) & done; wait"
```

| Check | Time | HPA CPU / Target | Replicas | Flask (`dssmn` / `w956f`) | `mongodb-0` |
|---|---|---|---|---|---|
| 1 | `22:32:32` | `<unknown>/70%` | 2 | `Metrics API not available` | — |
| 2 | `22:32:47` | `<unknown>/70%` | 2 | `3m` (`70Mi`) / `3m` (`72Mi`) | `27m` (`200Mi`) |
| 3 | `22:33:02` | `1%/70%` | 2 | `3m` (`70Mi`) / `3m` (`72Mi`) | `27m` (`200Mi`) |
| 4 | `22:33:18` | `1%/70%` | 2 | `3m` (`70Mi`) / `3m` (`72Mi`) | `27m` (`200Mi`) |
| 5 | `22:33:33` | `107%/70%` | 2 | `228m` (`75Mi`) / `200m` (`73Mi`) | `137m` (`187Mi`) |
| 6 | `22:33:49` | `107%/70%` | **4** | `228m` (`75Mi`) / `200m` (`73Mi`) | `137m` (`187Mi`) |
| 7 | `22:34:04` | `107%/70%` | **4** | `228m` (`75Mi`) / `200m` (`73Mi`) | `137m` (`187Mi`) |
| 8 | `22:34:20` | `107%/70%` | **4** | `228m` (`75Mi`) / `200m` (`73Mi`) | `137m` (`187Mi`) |

*(The `load-generator-db` pod itself used `690m` CPU / `11Mi` memory during Checks 5–8. Identical readings across Checks 5–8 reflect `metrics-server`'s scrape window.)*

- **Sample response under peak load** (`kubectl exec load-generator-db -- wget -q -O- http://flask-service/data`):
  ```json
  [{"name":"alice","role":"learner"},{"name":"bob","test":"persistence"}]
  ```
- **Scaled Flask pods after Check 8** (`mongodb-0` stayed at `1` restart from the earlier cluster restart — `0` new restarts under load):
  ```text
  NAME                         READY   STATUS    RESTARTS        AGE
  flask-app-6bddd584b5-dscwg   1/1     Running   0               94s
  flask-app-6bddd584b5-dssmn   1/1     Running   1 (4m18s ago)   7h18m
  flask-app-6bddd584b5-qt9dn   1/1     Running   0               94s
  flask-app-6bddd584b5-w956f   1/1     Running   1 (4m18s ago)   7h18m
  mongodb-0                    1/1     Running   1 (4m18s ago)   7h9m
  ```
- **Scaling math:** Average Flask CPU = `(228m + 200m) / 2 = 214m` (`107%` of `200m` request) → `ceil(2 × (107 / 70)) = ceil(3.057) = 4` replicas. Meanwhile, `mongodb-0` stayed comfortably inside its `500m`/`500M` limits (`137m` CPU, `187Mi` memory).
- Cleaned up with `kubectl delete pod load-generator-db`.

### Issues & Observations Encountered

1. **PowerShell `curl` & `ConvertTo-Json` quirks:** On Windows PowerShell 5.1, `curl` aliases `Invoke-WebRequest`, and `ConvertTo-Json` wraps a 1-element array from `Invoke-RestMethod` in `{"value": [...], "Count": 1}`. Using `Invoke-RestMethod` for `POST` and `curl.exe` for raw `GET` avoided quote-escaping bugs and returned the exact JSON array.
2. **Existing Minikube profile memory:** `minikube start --memory=2500` warned that memory cannot be changed on an existing profile; Minikube reused it cleanly (`3%` CPU and `19%` RAM used at idle).
3. **Initial `<unknown>/70%` HPA reading:** Expected for ~30–60s after deployment or cluster restart until `metrics-server` completes its first scrape.
4. **Stopped Minikube & `metrics-server` warm-up:** After a host restart, `kubectl` reported `127.0.0.1:49782` connection refused because Minikube was stopped. After `minikube start`, `metrics-server` took ~15–30s before `kubectl top pods` stopped returning `Metrics API not available`, and returned cached readings between scrape cycles.

---

## 7. Screenshots

| Deployment | HPA Before Load |
|---|---|
| ![Deployment](screenshots/deployment.png) | ![HPA before load](screenshots/before-load.png) |

| HPA Scaling | Scaled Pods |
|---|---|
| ![HPA scaling](screenshots/scaling.png) | ![Scaled pods](screenshots/pods-scaled.png) |

| API Endpoints | Data Persistence |
|---|---|
| ![API endpoints](screenshots/endpoints.png) | ![Persistence](screenshots/persistence.png) |

---

## 8. Troubleshooting

| Symptom | Likely Cause | Fix |
|---|---|---|
| `dial tcp 127.0.0.1:<port>: connectex: ... actively refused` | Minikube (or Docker Desktop) is stopped | Start Docker Desktop, then run `minikube start` |
| `flask-hpa` shows `cpu: <unknown>/70%` | `metrics-server` is disabled or still warming up | Run `minikube addons enable metrics-server` and wait ~30–60s |
| `MongoServerError: Authentication failed` | Wrong credentials or missing `?authSource=admin` | Check `k8s/mongodb-secret.yaml` and ensure URI includes `?authSource=admin` |
| `ImagePullBackOff` on `flask-app` | Image repo is private or typo in `image:` | Make Docker Hub repo **Public** and verify `image:` in `k8s/flask-deployment.yaml` |

---

## 9. Cleanup

To remove all application resources from Minikube:

```powershell
kubectl delete -f k8s/
```

*(Because `mongodb-pv` uses `persistentVolumeReclaimPolicy: Retain`, data in `/data/mongodb` on the Minikube node is preserved unless you manually delete it inside Minikube.)*
