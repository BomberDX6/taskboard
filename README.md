# TaskBoard : conteneurisation et orchestration d'une application web

TaskBoard est une petite application de gestion de tâches (créer, lister, terminer, supprimer).
Ce dépôt la **conteneurise avec Docker** puis la **déploie sur Kubernetes** de façon reproductible,
configurable, sécurisée et résiliente : une application web Node.js à 2 réplicas et une base
PostgreSQL persistante, dans le namespace `taskboard`.

Ce que le déploiement démontre :

- l'application est accessible depuis le navigateur du poste hôte, **la base de données ne l'est pas** ;
- on peut supprimer **n'importe quel Pod** : l'application revient seule et **aucune donnée n'est perdue** ;
- **aucun mot de passe** n'apparaît en clair dans le code, dans Git ou dans les images Docker.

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
|   |-- architecture.png, architecture.svg
|   |-- securite/                 # rapports Trivy (bonus DOC-7)
|   |-- rapport.md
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
bash scripts/scan-image.sh 1.0.0        # Windows : dans Git Bash, ou "C:\Program Files\Git\bin\bash.exe" scripts/scan-image.sh 1.0.0
```

Trivy tourne dans un conteneur (rien à installer) et écrit ses rapports dans `docs/securite/`.
Sous Windows, préférer la version Bash : `scan-image.ps1` fonctionne, mais Windows PowerShell 5.1
enregistre les rapports en UTF-16 avec des bordures de tableau illisibles.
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
| `30-web-deployment.yaml` | Deployment web, 2 réplicas, sondes, ressources, securityContext | K8S-2 à 5, SEC-2 |
| `31-web-service.yaml` | Service NodePort `web` (30080) | K8S-6 |
| `32-web-pdb.yaml` | PodDisruptionBudget (au moins 1 Pod web disponible) | résilience |
| `40-ingress.yaml` | Ingress NGINX `taskboard.local`, HTTP + HTTPS | bonus K8S-8 |
| `50-web-hpa.yaml` | HorizontalPodAutoscaler 2 à 5 Pods | bonus K8S-9 |
| `60-networkpolicy.yaml` | NetworkPolicy : refus par défaut, 5432 réservé à `tier: web` | bonus SEC-3 |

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

## Prérequis et versions

| Outil | Version minimale | Version utilisée par l'équipe |
|---|---|---|
| Docker (Desktop ou Engine) | 24 | 28.4.0 (Docker Desktop, Windows 11, WSL 2) |
| minikube (cluster recommandé) | 1.33 | v1.39.0 (pilote docker, CNI calico) |
| kubectl (même version mineure que le cluster, à une près) | 1.30 | client v1.37.2, cluster v1.37.0 |
| Git | 2.30 | 2.51.0.windows.1 |
| Node.js (facultatif, pour lancer les tests hors Docker) | 22 | non requis : tests exécutés dans Docker et dans la CI |

Systèmes testés : Windows 10/11 (Docker Desktop + WSL 2), macOS, Linux. Sous Windows, toutes les
commandes existent en version **PowerShell** (`scripts/*.ps1`) ; les scripts `.sh` fonctionnent
aussi dans **Git Bash**.

Sous Windows, utiliser le **pilote docker** de minikube (`minikube start --driver=docker`) et le
**profil par défaut** `minikube` : les scripts ne chargent automatiquement l'image que dans un
contexte kubectl nommé `minikube*`.

## Démarrage rapide

```bash
git clone https://github.com/BomberDX6/taskboard.git
cd taskboard
minikube start --cni=calico
minikube addons enable ingress            # facultatif (bonus Ingress)
minikube addons enable metrics-server     # facultatif (bonus HPA)
bash scripts/deploy.sh                    # PowerShell : .\scripts\deploy.ps1
minikube service web -n taskboard         # ouvre l'application dans le navigateur
```

`deploy.sh` enchaîne exactement les étapes décrites ci-dessous ; chacune peut aussi être faite à la main.

## Déploiement pas à pas

### 1. Démarrer le cluster

```bash
minikube start --cni=calico
kubectl get nodes                         # STATUS Ready
kubectl get pods -n kube-system           # attendre que calico-node soit Running
```

`--cni=calico` installe un plugin réseau qui applique les NetworkPolicy (bonus SEC-3). Un cluster
déjà créé sans cette option n'en change pas : `minikube delete` puis relancer la commande.

### 2. Construire l'image et la charger dans le cluster

```bash
docker build -t taskboard-web:1.0.0 app/
minikube image load taskboard-web:1.0.0
minikube image ls | grep taskboard        # PowerShell : minikube image ls | Select-String taskboard
```

(équivalent : `bash scripts/build-image.sh 1.0.0`). Le Deployment utilise
`imagePullPolicy: IfNotPresent` : l'image chargée est utilisée telle quelle, sans registre.

### 3. Créer le namespace et le Secret

```bash
kubectl apply -f k8s/00-namespace.yaml
kubectl create secret generic db-credentials -n taskboard --from-literal=DB_PASSWORD='<mot-de-passe-fort>'
```

(équivalent avec un mot de passe aléatoire : `bash scripts/create-secret.sh`). Le mot de passe est
fixé **au premier démarrage** de la base : le changer ensuite impose de repartir d'un volume vide
(voir Dépannage).

### 4. Déployer

```bash
kubectl apply -f k8s/
kubectl get all -n taskboard
kubectl rollout status statefulset/db -n taskboard
kubectl rollout status deployment/web -n taskboard
```

### 5. Accéder à l'application

| Méthode | Commande / adresse |
|---|---|
| minikube (tous systèmes) | `minikube service web -n taskboard` (sous Windows/macOS, laisser ce terminal ouvert) |
| NodePort direct (Linux) | `http://$(minikube ip):30080` |
| Ingress (bonus) | `http://taskboard.local` et `https://taskboard.local` (voir section Bonus) |

## Recette : scénarios T1 à T9

Dans les commandes, `$URL` est l'adresse de l'application :

- **Linux** : `URL=$(minikube service web -n taskboard --url)`
- **Windows / macOS** (driver Docker) : lancer `minikube service web -n taskboard --url` dans un
  terminal dédié, **le laisser ouvert**, et copier l'adresse affichée :
  `URL=http://127.0.0.1:<port>` (Bash) ou `$URL = "http://127.0.0.1:<port>"` (PowerShell).
  Le port change à chaque lancement du tunnel.

Pour visualiser T5 et T9 en direct, lancer dans un autre terminal :
`bash scripts/watch.sh "$URL"` (PowerShell : `.\scripts\watch.ps1 -Url $URL`). Chaque ligne affiche
le Pod qui a répondu et sa version ; Ctrl+C donne le bilan des requêtes réussies / en échec.

### T1 : déploiement complet

```bash
kubectl apply -f k8s/
kubectl get all -n taskboard
kubectl wait --for=condition=Ready pods --all -n taskboard --timeout=120s
```

Attendu : `db-0` et les 2 Pods `web-...` sont `Running` et `1/1` en moins de 2 minutes.

### T2 : accès externe

```bash
minikube service web -n taskboard
```

Attendu : le navigateur s'ouvre, la liste des tâches s'affiche avec le nom du Pod en haut de page.

### T3 : écriture et lecture

Créer 3 tâches dans l'interface, ou :

```bash
for t in "Tache 1" "Tache 2" "Tache 3"; do
  curl -s -X POST "$URL/api/tasks" -H "Content-Type: application/json" -d "{\"titre\":\"$t\"}"; echo
done
curl -s "$URL/api/tasks"
```

```powershell
"Tache 1","Tache 2","Tache 3" | ForEach-Object {
  Invoke-RestMethod -Method Post -Uri "$URL/api/tasks" -ContentType "application/json" -Body (@{ titre = $_ } | ConvertTo-Json)
}
Invoke-RestMethod "$URL/api/tasks" | Format-Table
```

Attendu : les tâches sont listées après un rafraîchissement.

### T4 : persistance

```bash
kubectl delete pod db-0 -n taskboard
kubectl get pods -n taskboard -w          # db-0 est recréé (Ctrl+C pour quitter)
kubectl get pvc -n taskboard              # toujours le même PVC db-data-db-0, Bound
curl -s "$URL/api/tasks"                  # PowerShell : Invoke-RestMethod "$URL/api/tasks"
```

Attendu : le Pod `db-0` est recréé, rattaché au même PVC, et les 3 tâches sont toujours là.

### T5 : auto-réparation

```bash
kubectl get pods -n taskboard -l tier=web
kubectl delete pod <nom-d-un-pod-web> -n taskboard   # remplacer par un nom affiché ci-dessus
kubectl get pods -n taskboard -l tier=web -w
```

Attendu : un nouveau Pod remplace celui supprimé ; `watch.sh` ne montre **aucun échec**, le second
réplica répond pendant ce temps (le `preStop` de 5 s laisse le Service retirer le Pod avant son arrêt).

### T6 : readiness

```bash
kubectl scale statefulset db --replicas=0 -n taskboard
kubectl get pods -n taskboard -w          # web : READY 0/1, RESTARTS reste à 0
kubectl describe pod -n taskboard -l tier=web | grep -i readiness   # PowerShell : | Select-String -Pattern readiness
kubectl scale statefulset db --replicas=1 -n taskboard
kubectl get pods -n taskboard -w          # db-0 prêt, puis les Pods web repassent à 1/1
```

Attendu : les Pods web deviennent « non prêts » (`/readyz` renvoie 503) mais **ne redémarrent pas**,
car la `livenessProbe` (`/healthz`) ne dépend pas de la base. Ils redeviennent prêts dès le retour de la base.
Compter une dizaine de secondes avant que la sonde ne détecte l'arrêt de la base.

### T7 : isolation de la base

```bash
kubectl get svc -n taskboard
```

Attendu : `db` est de type `ClusterIP` (et `db-headless` sans IP), **aucun NodePort** ;
seul `web` est de type `NodePort` (`80:30080`).

### T8 : secrets

```bash
# Aucune valeur de mot de passe dans le dépôt : seulement des noms de variables
git grep -n -i "password"
# Recherche de la VRAIE valeur du mot de passe dans Git et dans l'image
PW=$(kubectl get secret db-credentials -n taskboard -o jsonpath='{.data.DB_PASSWORD}' | base64 -d)
git grep -c -F "$PW"; git log -p --all | grep -c -F "$PW"      # 0 occurrence
docker history --no-trunc taskboard-web:1.0.0 | grep -c -i -e password -e "$PW"   # 0
docker image inspect -f '{{json .Config.Env}}' taskboard-web:1.0.0              # pas de DB_PASSWORD
# Analyse automatique des secrets du dépôt
docker run --rm -v "$PWD:/src" aquasec/trivy:0.77.0 fs --scanners secret /src
```

```powershell
$PW = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl get secret db-credentials -n taskboard -o jsonpath='{.data.DB_PASSWORD}')))
(git log -p --all | Select-String -SimpleMatch $PW).Count                     # 0
(docker history --no-trunc taskboard-web:1.0.0 | Select-String -SimpleMatch $PW).Count   # 0
docker image inspect -f '{{json .Config.Env}}' taskboard-web:1.0.0          # pas de DB_PASSWORD
docker run --rm -v "${PWD}:/src" aquasec/trivy:0.77.0 fs --scanners secret /src
```

Attendu : aucun mot de passe en clair. Le seul endroit où il existe est le Secret Kubernetes
(encodé en base64, voir le rapport pour sa protection en production). Ne jamais afficher `$PW`.

### T9 : mise à jour progressive et retour arrière

```bash
bash scripts/build-image.sh 1.1.0         # PowerShell : .\scripts\build-image.ps1 -Version 1.1.0
minikube image ls | grep taskboard        # 1.0.0 et 1.1.0 présentes (PowerShell : | Select-String taskboard)
kubectl annotate deployment/web -n taskboard kubernetes.io/change-cause="Passage en 1.1.0" --overwrite
kubectl set image deployment/web web=taskboard-web:1.1.0 -n taskboard
kubectl rollout status deployment/web -n taskboard
kubectl rollout history deployment/web -n taskboard
kubectl rollout undo deployment/web -n taskboard
kubectl rollout status deployment/web -n taskboard
```

Attendu : `watch.sh` montre la version passer de 1.0.0 à 1.1.0 Pod par Pod **sans aucun échec**
(stratégie `RollingUpdate` avec `maxUnavailable: 0`), puis revenir en 1.0.0 avec `rollout undo`.
La page d'accueil affiche aussi la version.

## Bonus

| Bonus | Démonstration |
|---|---|
| **APP-6** nom du Pod | Rafraîchir la page : le nom du Pod change (chaque chargement ouvre une nouvelle connexion). Ou `scripts/watch.sh`. |
| **DOC-7** Trivy | `bash scripts/scan-image.sh` : rapports dans `docs/securite/`, commentés dans le rapport. |
| **DB-7** readiness base | `kubectl describe pod db-0 -n taskboard` : sonde `pg_isready`. |
| **K8S-8** Ingress HTTPS | Voir ci-dessous. |
| **K8S-9** HPA | Voir ci-dessous. |
| **SEC-3** NetworkPolicy | Voir ci-dessous. |

### Ingress (K8S-8)

```bash
minikube addons enable ingress
kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx
kubectl apply -f k8s/40-ingress.yaml      # déjà fait par kubectl apply -f k8s/
```

Le certificat auto-signé est créé par `deploy.sh` dans le Secret TLS `taskboard-tls`. À la main :

```bash
openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=taskboard.local" \
  -addext "subjectAltName=DNS:taskboard.local" -keyout tls.key -out tls.crt
kubectl create secret tls taskboard-tls -n taskboard --cert=tls.crt --key=tls.key
rm tls.key tls.crt                        # la clé privée ne doit pas rester sur le disque
```

Résolution du nom `taskboard.local` :

| Système | Commande | Ligne du fichier hosts |
|---|---|---|
| Linux | `echo "$(minikube ip) taskboard.local" \| sudo tee -a /etc/hosts` | `<minikube ip> taskboard.local` |
| macOS | `minikube tunnel` (terminal laissé ouvert) + éditer `/etc/hosts` avec `sudo` | `127.0.0.1 taskboard.local` |
| Windows | `minikube tunnel` (terminal administrateur laissé ouvert) + éditer `C:\Windows\System32\drivers\etc\hosts` en administrateur | `127.0.0.1 taskboard.local` |

Test : `curl http://taskboard.local/healthz` et `curl -k https://taskboard.local/healthz`
(`-k` : certificat auto-signé).

### Autoscaling (K8S-9)

```bash
minikube addons enable metrics-server
kubectl get hpa -n taskboard              # TARGETS passe de <unknown> à x%/70% après ~1 min
# Générer de la charge depuis le cluster (la commande reste silencieuse, c'est normal) :
kubectl run charge -n taskboard --rm -i --restart=Never --image=busybox:1.37 -- \
  /bin/sh -c "while true; do wget -q -O /dev/null http://web/api/tasks; done"
# Dans un autre terminal :
kubectl get hpa -n taskboard -w           # REPLICAS monte jusqu'à 5, puis revient à 2 après l'arrêt (Ctrl+C)
kubectl get pods -n taskboard -l tier=web # Pods web supplémentaires
```

(`kubectl get hpa,pods -w` n'est plus accepté par les versions récentes de kubectl : un seul type
de ressource par commande avec `-w`.)

### NetworkPolicy (SEC-3)

Nécessite `minikube start --cni=calico`. Un Pod **sans** le label `tier: web` ne peut pas joindre la
base ; le même Pod **avec** le label le peut :

```bash
kubectl run np-test -n taskboard --rm -i --restart=Never --image=postgres:16.16-alpine \
  --command -- pg_isready -h db -p 5432 -t 5
# -> db:5432 - no response
kubectl run np-test -n taskboard --rm -i --restart=Never --image=postgres:16.16-alpine \
  --labels=tier=web --command -- pg_isready -h db -p 5432 -t 5
# -> db:5432 - accepting connections
```

(Sous PowerShell, remplacer le `\` de fin de ligne par un accent grave `` ` `` ou tout écrire sur une ligne.)

## Sécurité : récapitulatif

- **Secrets** : mot de passe uniquement dans le Secret `db-credentials`, créé hors Git ; modèle commenté ; `.env` et clés ignorés par Git et par Docker ; vérifié par T8 et par la CI.
- **Image** : base officielle figée, multi-étapes, sans npm ni dépendances de dev, `npm ci --ignore-scripts`, utilisateur non-root, code en lecture seule, analysée par Trivy.
- **Conteneur web** : `runAsNonRoot`, `allowPrivilegeEscalation: false`, système de fichiers racine en lecture seule, toutes les capabilities retirées, profil seccomp `RuntimeDefault`, pas de jeton d'API Kubernetes monté.
- **Conteneur base** : `allowPrivilegeEscalation: false`, racine en lecture seule, capabilities réduites aux 5 utilisées au démarrage par l'image officielle, processus PostgreSQL exécuté en utilisateur `postgres`.
- **Réseau** : base en ClusterIP sans NodePort ; NetworkPolicy « refus par défaut » et port 5432 réservé aux Pods web.
- **Namespace** : Pod Security Admission au niveau `baseline` (Pods privilégiés, `hostPath`, `hostNetwork` refusés).
- **Code** : SQL paramétré, validation des entrées, en-têtes de sécurité, pas de fuite d'erreurs internes.

## Adapter à un autre environnement (cloud, production)

| Paramètre | Local (ce dépôt) | Production / cloud |
|---|---|---|
| Image | `minikube image load` | Registre (GHCR, Docker Hub, ECR...) avec tag immuable ou digest, `imagePullSecrets` si privé |
| Exposition | NodePort 30080, Ingress auto-signé | Ingress ou Service `LoadBalancer`, vrai certificat (cert-manager + Let's Encrypt) |
| Stockage | StorageClass par défaut de minikube (hostPath) | StorageClass du fournisseur (`storageClassName`), taille adaptée, sauvegardes |
| Base de données | PostgreSQL 1 réplica dans le cluster | Base managée (RDS, Cloud SQL...) ou opérateur (CloudNativePG) avec réplication et sauvegardes |
| Secrets | `kubectl create secret` | Chiffrement d'etcd au repos, Sealed Secrets, External Secrets + Vault / gestionnaire du cloud |
| Ressources | requests/limits de démonstration | Ajustées d'après les métriques réelles (Prometheus) |
| Disponibilité | 1 nœud | Plusieurs nœuds / zones, `topologySpreadConstraints`, HPA |
| Sécurité | PSA `baseline` | PSA `restricted`, NetworkPolicy en sortie (egress), scans bloquants dans la CI |
| Variantes | Un seul jeu de manifestes | Overlays Kustomize ou chart Helm dev / prod |

## Dépannage

| Symptôme | Cause probable | Solution |
|---|---|---|
| Pod web `ErrImagePull` / `ImagePullBackOff` | Image absente du cluster (par exemple profil minikube autre que `minikube`) | `minikube image load taskboard-web:1.0.0` puis `kubectl rollout restart deployment/web -n taskboard` |
| Pod `CreateContainerConfigError` | Secret `db-credentials` absent | `bash scripts/create-secret.sh` (les Pods redémarrent seuls) |
| Pods web `0/1`, logs `password authentication failed` | Secret modifié après l'initialisation de la base | Repartir d'une base vide : `kubectl delete statefulset db -n taskboard`, `kubectl delete pvc db-data-db-0 -n taskboard`, puis `kubectl apply -f k8s/` |
| Pods bloqués en `ContainerCreating` | Plugin réseau Calico pas encore prêt | `kubectl get pods -n kube-system` et attendre `calico-node` Running |
| `failed calling webhook "validate.nginx.ingress.kubernetes.io"` | Contrôleur Ingress pas encore démarré | `kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx` puis relancer `kubectl apply -f k8s/` |
| HPA `<unknown>` | metrics-server absent ou pas encore prêt | `minikube addons enable metrics-server`, attendre 1 minute |
| NetworkPolicy sans effet | Cluster créé sans Calico | `minikube delete` puis `minikube start --cni=calico` |
| `minikube service` n'ouvre rien (Windows/macOS) | Tunnel du driver Docker | Garder le terminal ouvert, ou utiliser l'URL affichée par `--url` |
| `PROVIDER_HYPERV_NOT_RUNNING` ou `GUEST_DRIVER_MISMATCH` (Windows) | Ancien cluster créé avec le pilote Hyper-V | PowerShell administrateur : `Stop-VM -Name minikube -TurnOff -Force`, `Remove-VM -Name minikube -Force`, `minikube delete --all`, puis `minikube start --driver=docker --cni=calico` |
| Rapports Trivy illisibles (`Ôöé`) sous Windows | Windows PowerShell 5.1 écrit en UTF-16 | Relancer `scan-image.sh` dans Git Bash |
| PowerShell refuse les scripts | Politique d'exécution | `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass` |
| Avertissement de version kubectl | kubectl trop éloigné du cluster | Utiliser `minikube kubectl -- <commande>` |

Commandes utiles : `kubectl logs -n taskboard -l tier=web --tail=50`,
`kubectl describe pod <nom> -n taskboard`, `kubectl get events -n taskboard --sort-by=.lastTimestamp`.

## Nettoyage

```bash
kubectl delete namespace taskboard        # supprime TOUT, données (PVC) comprises
# ou : bash scripts/cleanup.sh            (PowerShell : .\scripts\cleanup.ps1)
docker compose down -v                    # si l'environnement Compose a été lancé
minikube delete                           # supprime le cluster lui-même
```

## Équipe et répartition du travail

| Partie | Membre | Contenu |
|---|---|---|
| 1. Initialisation et application | Membre 1 : Julien Kupfer | Dépôt GitHub, arborescence, application Node.js (APP-1 à APP-6), tests, schéma d'architecture |
| 2. Conteneurisation | Membre 2 : Leonard Kassab | Dockerfile multi-étapes, `.dockerignore`, Compose, SQL d'initialisation, Trivy, CI (DOC-1 à DOC-7) |
| 3. Kubernetes : données et configuration | Membre 3 : Jean-Marc Hedel | Namespace, ConfigMaps, modèle de Secret, StatefulSet PostgreSQL, PVC, Services (DB-1 à DB-7, SEC-1) |
| 4. Kubernetes : application et exposition | Membre 4 : Boris Paly | Deployment web, NodePort, PDB, Ingress, HPA, NetworkPolicy, scripts de déploiement, README, rapport (K8S-1 à K8S-9, SEC-2, SEC-3) |
| 5. Intégration et soutenance | Toute l'équipe | Déploiement sur cluster vierge, recette T1 à T9, rapport PDF |