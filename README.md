# TaskBoard : conteneurisation et orchestration d'une application web

TaskBoard est une petite application de gestion de tâches (créer, lister, terminer, supprimer).
Ce dépôt la **conteneurise avec Docker** puis la **déploie sur Kubernetes** de façon reproductible,
configurable, sécurisée et résiliente : une application web Node.js à 2 réplicas et une base
PostgreSQL persistante, dans le namespace `taskboard`.

Ce que le déploiement démontre :

- l'application est accessible depuis le navigateur du poste hôte, **la base de données ne l'est pas** ;
- on peut supprimer **n'importe quel Pod** : l'application revient seule et **aucune donnée n'est perdue** ;
- **aucun mot de passe** n'apparaît en clair dans le code, dans Git ou dans les images Docker.

## Avancement du projet

| Partie | Contenu | État |
|---|---|---|
| 1 | Initialisation du dépôt et application | terminée |
| 2 | Conteneurisation (Docker, Compose, CI) | terminée |
| 3 | Kubernetes : base de données et configuration | terminée |
| 4 | Kubernetes : application web, exposition, sécurité, recette | à venir |

## Architecture

![Architecture TaskBoard](docs/architecture.png)

| Composant | Objet Kubernetes | Pourquoi ce choix |
|---|---|---|
| Base de données PostgreSQL 16 | `StatefulSet` « db » (1 réplica) + PVC `db-data-db-0` (1 Gi) | Composant avec état : identité stable (`db-0`) et volume ré-attaché au Pod recréé |
| Application web Node.js | `Deployment` « web » (2 réplicas) | Composant sans état : réplicas interchangeables, remplacés automatiquement |
| Accès à la base | `Service` ClusterIP « db » (+ `db-headless` pour le StatefulSet) | Nom DNS stable `db`, joignable uniquement dans le cluster |
| Accès à l'application | `Service` NodePort « web » (30080) + `Ingress` (bonus) | Point d'entrée depuis l'extérieur du cluster |
| Configuration | `ConfigMap` « web-config » + `Secret` « db-credentials » | Séparer le code, la configuration non sensible et le mot de passe |
| Initialisation | `ConfigMap` « db-init » | Schéma SQL et données d'exemple créés au premier démarrage |
| Résilience (bonus) | `HorizontalPodAutoscaler`, `PodDisruptionBudget` | 2 à 5 Pods web selon la charge, toujours au moins 1 disponible |
| Isolation (bonus) | `NetworkPolicy` | Le port 5432 n'est ouvert qu'aux Pods `tier: web` |

Source du schéma : [`docs/architecture.svg`](docs/architecture.svg).

## Arborescence du dépôt

```text
taskboard/
|-- app/                          # application Node.js (Express 5 + PostgreSQL)
|   |-- src/                      # server.js, app.js (routes), db.js (SQL), config.js (variables d'env.)
|   |-- public/                   # page web : app.js, style.css
|   |-- test/                     # tests unitaires (node:test + supertest)
|   |-- package.json, package-lock.json
|   |-- Dockerfile                # build multi-étapes, utilisateur non-root
|   `-- .dockerignore
|-- compose.yaml                  # lancement local (docker compose up)
|-- .env.example                  # modèle de configuration locale (le vrai .env n'est pas versionné)
|-- db/init/01-schema.sql         # schéma SQL (Compose) ; même contenu que la ConfigMap db-init
|-- k8s/
|   |-- 00-namespace.yaml
|   |-- 10-configmap.yaml
|   |-- 11-secret.example.yaml    # modèle, sans vrai mot de passe
|   |-- 12-db-init-configmap.yaml # script SQL d'initialisation
|   |-- 20-db-statefulset.yaml    # inclut le volumeClaimTemplate
|   |-- 21-db-service.yaml        # ClusterIP (+ headless)
|   |-- 30-web-deployment.yaml
|   |-- 31-web-service.yaml       # NodePort 30080
|   |-- 32-web-pdb.yaml           # PodDisruptionBudget
|   |-- 40-ingress.yaml           # bonus : Ingress HTTP/HTTPS
|   |-- 50-web-hpa.yaml           # bonus : autoscaling
|   `-- 60-networkpolicy.yaml     # bonus : isolation réseau
|-- scripts/                      # déploiement, Secret, image, recette (Bash + PowerShell)
|-- .github/workflows/ci.yml      # pipeline DevSecOps (tests, build, Trivy, validation k8s)
|-- docs/
|   |-- architecture.png
|   `-- rapport.pdf
`-- README.md
```

## L'application

Node.js 24 (Express 5) avec le pilote PostgreSQL `pg`. Une ressource « tâche » : `id`, `titre`,
`terminee`, `date_creation`.

| Méthode | Route | Rôle |
|---|---|---|
| `GET` | `/` | Page web ; affiche le **nom du Pod** qui a servi la requête et la version (APP-6) |
| `GET` | `/healthz` | 200 si le processus fonctionne, **sans interroger la base** (APP-4) |
| `GET` | `/readyz` | 200 si la base répond, **503** sinon (APP-5) |
| `GET` | `/api/info` | `{ "pod": ..., "version": ... }` (démonstration de la répartition de charge) |
| `GET` | `/api/tasks` | Liste des tâches |
| `POST` | `/api/tasks` | Création : `{ "titre": "..." }` → 201 |
| `GET` | `/api/tasks/:id` | Lecture (404 si absente) |
| `PATCH` | `/api/tasks/:id` | Mise à jour partielle : `{ "titre"?: "...", "terminee"?: true }` |
| `PUT` | `/api/tasks/:id` | Remplacement : `{ "titre": "...", "terminee": false }` |
| `DELETE` | `/api/tasks/:id` | Suppression → 204 |

**Toute la configuration vient des variables d'environnement (APP-3)** ; l'application refuse de
démarrer s'il en manque une, plutôt que d'utiliser une valeur cachée dans le code.

| Variable | Exemple | Fournie par (Kubernetes) |
|---|---|---|
| `DB_HOST` | `db` | ConfigMap `web-config` (nom du Service) |
| `DB_PORT` | `5432` | ConfigMap `web-config` |
| `DB_NAME` | `taskboard` | ConfigMap `web-config` |
| `DB_USER` | `taskboard` | ConfigMap `web-config` |
| `DB_PASSWORD` | *(secret)* | Secret `db-credentials` |
| `APP_PORT` | `3000` | ConfigMap `web-config` |

Sécurité applicative : requêtes SQL paramétrées (pas d'injection SQL), validation des entrées,
corps JSON limité à 10 ko, en-têtes de sécurité (CSP, `X-Frame-Options`...), aucune pile d'erreur
renvoyée au client, contenu inséré dans la page avec `textContent` (pas de XSS).

Tests unitaires (sans base de données, un faux dépôt en mémoire remplace PostgreSQL) :

```bash
cd app
npm ci
npm test
```

## Conteneurisation (Docker)

### L'image `taskboard-web`

Le [`Dockerfile`](app/Dockerfile) est **multi-étapes** :

| Étape | Contenu | Dans l'image finale ? |
|---|---|---|
| `deps` | `npm ci --omit=dev --ignore-scripts` : dépendances de production | oui (`node_modules` seul) |
| `test` | dépendances de développement + `npm test` | **non** |
| `runtime` | `node:24.24.0-alpine3.25`, sans npm/npx/yarn/corepack, code en lecture seule, `USER 1000:1000` | c'est l'image finale |

- Image de base officielle légère, **version figée** (pas de `latest`) (DOC-1).
- Outils de build et dépendances de développement absents de l'image finale (DOC-2).
- Exécution avec l'utilisateur non-root `node` (uid 1000), en notation numérique pour que Kubernetes puisse vérifier `runAsNonRoot` (DOC-3).
- [`.dockerignore`](app/.dockerignore) : `node_modules`, `.git`, `.env`, clés, fichiers de secrets... ne sont jamais envoyés au build (DOC-4).
- Image versionnée `taskboard-web:1.0.0` et chargée dans le cluster (DOC-5).

```bash
docker build -t taskboard-web:1.0.0 app/                 # image finale
docker build --target test app/                          # exécute les tests dans Docker
docker build --build-arg APP_VERSION=1.1.0 -t taskboard-web:1.1.0 app/   # nouvelle version (T9)
docker image inspect -f '{{.Config.User}}' taskboard-web:1.0.0          # -> 1000:1000
```

Ou avec le script, qui charge aussi l'image dans minikube / kind : `bash scripts/build-image.sh 1.0.0`
(PowerShell : `.\scripts\build-image.ps1 -Version 1.0.0`).

### Lancement local avec Docker Compose (DOC-6)

```bash
cp .env.example .env        # PowerShell : Copy-Item .env.example .env
# éditer .env et renseigner DB_PASSWORD (obligatoire)
docker compose up --build
```

Application sur <http://localhost:8080>. La base n'a **aucun port publié** : seule l'application
la joint, par le réseau interne de Compose. Arrêt : `docker compose down` (ajouter `-v` pour
effacer les données).

### Analyse de vulnérabilités (bonus DOC-7)

```bash
bash scripts/scan-image.sh 1.0.0        # PowerShell : .\scripts\scan-image.ps1 -Version 1.0.0
```

Trivy tourne dans un conteneur (rien à installer) et écrit ses rapports dans `docs/securite/`.
Constat principal : l'image de base `node:24.24.0-alpine3.25` contient des vulnérabilités HIGH
**dans npm** (paquets `tar`, `glob`, `minimatch`) ; npm étant supprimé de l'étape finale,
l'image `taskboard-web` n'en contient plus. Analyse détaillée dans le rapport.

### Intégration continue

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) s'exécute à chaque push : tests unitaires et
`npm audit`, build multi-étapes, vérification de l'utilisateur non-root et de l'absence de mot de
passe dans l'image, Trivy (image, secrets du dépôt, configuration), validation des manifestes
Kubernetes avec kubeconform.

## Manifestes Kubernetes

| Fichier | Contenu | Exigences |
|---|---|---|
| `00-namespace.yaml` | Namespace `taskboard` (Pod Security « baseline ») | K8S-1 |
| `10-configmap.yaml` | ConfigMap `web-config` : `DB_HOST=db`, port, nom de base, utilisateur, port applicatif | K8S-3, DB-3 |
| `11-secret.example.yaml` | **Modèle** du Secret, entièrement commenté (voir ci-dessous) | SEC-1 |
| `12-db-init-configmap.yaml` | ConfigMap `db-init` : script SQL monté dans `/docker-entrypoint-initdb.d` | DB-5 |
| `20-db-statefulset.yaml` | StatefulSet PostgreSQL 16 + volumeClaimTemplate 1 Gi, sondes `pg_isready` | DB-1, 2, 4, 7 |
| `21-db-service.yaml` | Service ClusterIP `db` + Service headless `db-headless` | DB-6 |

Tous les objets portent les labels `app: taskboard` et `tier: web` ou `tier: db` (K8S-1).

### Pourquoi le modèle de Secret est-il commenté ?

`kubectl apply -f k8s/` applique **tous** les fichiers YAML du dossier. Si le modèle contenait un
objet Secret valide, chaque `apply` remplacerait le vrai mot de passe par la valeur d'exemple.
Le modèle est donc entièrement commenté : `kubectl` l'ignore, et le vrai Secret est créé à part,
sans jamais toucher Git :

```bash
kubectl create secret generic db-credentials -n taskboard --from-literal=DB_PASSWORD='<mot-de-passe-fort>'
# ou, avec un mot de passe aléatoire de 32 caractères :
bash scripts/create-secret.sh           # PowerShell : .\scripts\create-secret.ps1
```

### Le script SQL existe en deux exemplaires

`db/init/01-schema.sql` (Docker Compose) et la ConfigMap `db-init` (Kubernetes) doivent rester
identiques : `bash scripts/check-db-init-sync.sh` le vérifie (lancé aussi par la CI).

### Tester la base seule sur Kubernetes

```bash
minikube start --cni=calico
kubectl apply -f k8s/00-namespace.yaml
bash scripts/create-secret.sh
kubectl apply -f k8s/
kubectl rollout status statefulset/db -n taskboard
kubectl exec -n taskboard db-0 -- psql -U taskboard -d taskboard -c 'SELECT * FROM taches;'
kubectl get svc,pvc -n taskboard        # db : ClusterIP, aucun NodePort ; PVC Bound
```

## Équipe et répartition du travail

| Partie | Membre | Contenu |
|---|---|---|
| 1. Initialisation et application | Membre 1 : `<Prénom Nom>` | Dépôt GitHub, arborescence, application Node.js (APP-1 à APP-6), tests, schéma d'architecture |
| 2. Conteneurisation | Membre 2 : `<Prénom Nom>` | Dockerfile multi-étapes, `.dockerignore`, Compose, SQL d'initialisation, Trivy, CI (DOC-1 à DOC-7) |
| 3. Kubernetes : données et configuration | Membre 3 : `<Prénom Nom>` | Namespace, ConfigMaps, modèle de Secret, StatefulSet PostgreSQL, PVC, Services (DB-1 à DB-7, SEC-1) |
| 4. Kubernetes : application et exposition | Membre 4 : `<Prénom Nom>` | Deployment web, NodePort, PDB, Ingress, HPA, NetworkPolicy, scripts de déploiement, README, rapport (K8S-1 à K8S-9, SEC-2, SEC-3) |
| 5. Intégration et soutenance | Toute l'équipe (poste hôte) | Déploiement sur cluster vierge, recette T1 à T9, captures, rapport PDF |
