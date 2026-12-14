# Projet Docker & Kubernetes : TaskBoard

**Conteneurisation et orchestration d'une application web**

Module Docker & Kubernetes · Rendu du 15 décembre 2026 · Soutenance du 16 décembre 2026

Équipe : Julien Kupfer, Leonard Kassab, Jean-Marc Hedel, Boris Paly
Dépôt : <https://github.com/BomberDX6/taskboard>

---

## 1. Contexte et objectifs

La jeune entreprise qui développe TaskBoard faisait tourner son application « à la main » sur un
serveur : mises en production risquées, perte de données en cas de panne, mot de passe de la base
écrit dans le code. Notre mission était de conteneuriser l'application avec Docker puis de la
déployer sur Kubernetes de façon **reproductible** (un `git clone` et quelques commandes),
**configurable** (aucune valeur en dur), **sécurisée** (aucun secret dans Git ni dans les images)
et **résiliente** (aucun Pod n'est indispensable, aucune donnée n'est perdue).

Résultat : l'ensemble se déploie avec `kubectl apply -f k8s/` après la création du Secret, ou en
une commande avec `scripts/deploy.sh` (ou `deploy.ps1` sous Windows). Les neuf scénarios de recette
T1 à T9 sont décrits dans le README et leurs résultats sont présentés en section 7.

## 2. Architecture

![Architecture](architecture.png)

Tous les objets sont dans le namespace `taskboard` et portent les labels `app: taskboard` et
`tier: web` ou `tier: db`.

- Le navigateur atteint le **Service `web` de type NodePort** (port 30080) ou, en bonus,
  l'**Ingress** `taskboard.local` (HTTP et HTTPS).
- Le Service répartit les connexions entre les **2 Pods web** du **Deployment `web`**, sans état.
- Les Pods web lisent leur configuration dans la **ConfigMap `web-config`** et le mot de passe dans
  le **Secret `db-credentials`**. Ils joignent la base par le nom DNS interne **`db`**.
- Le **Service `db` (ClusterIP)** mène au Pod **`db-0`** du **StatefulSet `db`** (PostgreSQL 16).
  Ses données sont sur le **PVC `db-data-db-0`** (1 Gi). Le schéma est créé au premier démarrage par
  le script SQL de la **ConfigMap `db-init`**.
- En bonus : **HPA** (2 à 5 Pods web), **PodDisruptionBudget**, **NetworkPolicy** (le port 5432
  n'est ouvert qu'aux Pods `tier: web`).

## 3. Choix techniques justifiés

### 3.1 Pile applicative

**Node.js 24 LTS, Express 5 et PostgreSQL 16.** Node.js produit une image finale légère et sans
compilation ; Express 5 propage automatiquement les erreurs des routes asynchrones vers le
gestionnaire d'erreurs, ce qui simplifie le code. PostgreSQL dispose d'une image officielle qui
gère nativement `POSTGRES_PASSWORD`, `PGDATA` et `/docker-entrypoint-initdb.d`.

Trois choix de code conditionnent le comportement dans Kubernetes :

1. **Configuration 100 % par variables d'environnement.** `config.js` refuse de démarrer s'il manque
   une variable, plutôt que d'utiliser une valeur cachée : une erreur de configuration est visible
   immédiatement dans `kubectl logs`.
2. **`/healthz` ne touche pas la base, `/readyz` si.** C'est ce qui permet le scénario T6 (voir 3.6).
3. **L'application survit à la disparition de la base.** Le pool `pg` émet un événement `error` quand
   une connexion inactive est coupée ; sans gestionnaire, Node.js arrête le processus. Nous l'avons
   ajouté : la base peut disparaître (T4, T6) sans faire redémarrer les Pods web.

Le code applique aussi des règles de sécurité classiques : requêtes SQL paramétrées, validation des
entrées, corps limité à 10 ko, en-têtes CSP et anti-clickjacking, aucune pile d'erreur renvoyée au
client, insertion du contenu dans la page par `textContent` (pas de XSS). 17 tests unitaires
(`node:test` + `supertest`) couvrent l'API, les sondes et la configuration, sans base de données.

### 3.2 Image Docker

| Choix | Justification |
|---|---|
| `node:24.24.0-alpine3.25` (version figée) | Image officielle légère ; une version figée rend le build reproductible (jamais `latest`) |
| Build multi-étapes `deps` / `test` / `runtime` | Les dépendances de dev (supertest) et les tests ne sont que dans l'étape `test` ; l'étape finale ne copie que `node_modules` de production et le code |
| `npm ci --ignore-scripts` | Installation exacte du `package-lock.json`, sans exécuter de scripts tiers (chaîne d'approvisionnement) |
| Suppression de npm, npx, yarn et corepack dans l'image finale | Inutiles à l'exécution et principale source de vulnérabilités (section 4) |
| Code appartenant à root, `USER 1000:1000` | Le processus n'est pas root et ne peut pas modifier son propre code ; l'UID numérique permet à Kubernetes de vérifier `runAsNonRoot` |
| `.dockerignore` | `node_modules`, `.git`, `.env`, clés et fichiers de secrets ne sont jamais envoyés au démon Docker |
| `ARG APP_VERSION` | La version (1.0.0, 1.1.0) est inscrite dans l'image et affichée sur la page : le rolling update T9 est visible |

L'image finale pèse environ 64 Mo compressés. Elle est chargée dans le cluster par
`minikube image load` ; le Deployment utilise `imagePullPolicy: IfNotPresent`.

### 3.3 StatefulSet pour la base, Deployment pour le web

Un Pod « nu » n'est recréé par personne s'il meurt : chaque composant est donc géré par un contrôleur.

- **Web → Deployment (2 réplicas).** L'application est sans état : les réplicas sont
  interchangeables, le ReplicaSet en recrée un si l'un disparaît (T5).
- **Base → StatefulSet (1 réplica).** PostgreSQL a un état : le StatefulSet garantit une identité
  stable (`db-0`) et, via le `volumeClaimTemplate`, un PVC (`db-data-db-0`) **lié à cette identité**.
  Quand `db-0` est supprimé (T4), le nouveau `db-0` récupère exactement le même volume. Le PVC n'est
  pas supprimé avec le StatefulSet, ce qui protège les données d'une erreur de manipulation. Le
  StatefulSet est associé à un Service *headless* `db-headless` qui donne au Pod un nom DNS stable.
  Un Deployment avec PVC aurait fonctionné pour un seul réplica, mais sans ces garanties (risque de
  deux Pods sur le même volume pendant une mise à jour).

`PGDATA` pointe vers un **sous-dossier** du volume : `initdb` exige un dossier vide, or certains
volumes contiennent un dossier `lost+found` à leur racine.

### 3.4 Types de Services

| Service | Type | Raison |
|---|---|---|
| `db` | ClusterIP | Nom DNS stable `db` utilisé par l'application (`DB_HOST=db`) ; adresse interne uniquement : la base n'est **jamais** exposée hors du cluster (T7) |
| `db-headless` | ClusterIP `None` | Exigé par le StatefulSet pour l'identité réseau du Pod |
| `web` | NodePort 30080 | Accès simple depuis le poste hôte sur minikube, sans composant supplémentaire |
| Ingress `web` (bonus) | Ingress NGINX | Nom d'hôte `taskboard.local`, HTTPS avec certificat auto-signé dans un Secret TLS ; c'est la méthode à privilégier en production |

### 3.5 Configuration et secrets

- **ConfigMap `web-config`** : `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `APP_PORT`, injectés
  par `envFrom`. Le StatefulSet lit **les mêmes clés** (`configMapKeyRef`) pour `POSTGRES_DB` et
  `POSTGRES_USER` : une seule source de vérité, l'application et la base ne peuvent pas diverger.
- **Secret `db-credentials`** : la clé `DB_PASSWORD`, injectée par `secretKeyRef` dans les deux
  composants. Il est créé hors Git (`kubectl create secret generic` ou `scripts/create-secret.sh`,
  qui génère un mot de passe aléatoire de 32 caractères).
- **Modèle `11-secret.example.yaml` entièrement commenté.** `kubectl apply -f k8s/` applique tous
  les fichiers du dossier : un modèle « valide » écraserait le vrai mot de passe par la valeur
  d'exemple à chaque déploiement. Commenté, il documente le format sans risque.
- **Script SQL dans la ConfigMap `db-init`**, monté en lecture seule dans
  `/docker-entrypoint-initdb.d`. Il n'est exécuté que si le volume est vide : un redémarrage ne
  réinitialise jamais les données. Le même SQL sert à Docker Compose (`db/init/`) ; un script de la
  CI vérifie que les deux copies sont identiques.

### 3.6 Sondes de santé

| Sonde | Web | Base |
|---|---|---|
| liveness | `GET /healthz` toutes les 10 s, 3 échecs → redémarrage | `pg_isready` (socket local), délai initial 30 s, 6 échecs tolérés : n'interrompt jamais une initialisation |
| readiness | `GET /readyz` toutes les 5 s, 2 échecs → retiré du Service | `pg_isready -h 127.0.0.1` : prête seulement quand le serveur accepte les connexions TCP (l'initialisation n'écoute que sur le socket local) |

La séparation liveness / readiness est la clé du scénario **T6** : quand la base est arrêtée,
`/readyz` renvoie 503, les Pods web passent à `0/1` et ne reçoivent plus de trafic, mais `/healthz`
continue de répondre 200, donc **aucun redémarrage en boucle**. Si la liveness dépendait de la base,
une panne de la base provoquerait le redémarrage de toute l'application (« effet domino »).

### 3.7 Ressources

| Conteneur | requests | limits | Justification |
|---|---|---|---|
| web | 100m CPU, 96 Mi | 500m CPU, 256 Mi | Le processus Node consomme environ 30 Mi en fonctionnement (mesuré avec `docker stats`) ; la limite laisse une marge pour les pics. La request CPU sert de base à l'HPA (cible 70 % = 70m) |
| postgres | 100m CPU, 128 Mi | 500m CPU, 512 Mi | Petite base de démonstration ; la limite mémoire couvre `shared_buffers` (128 Mo par défaut) et les connexions |

Les *requests* garantissent la place lors de l'ordonnancement ; les *limits* empêchent un conteneur
de priver les autres (CPU bridé, mémoire : conteneur tué). Total demandé (2 web + base) : 300m CPU et
320 Mi, compatible avec un minikube par défaut (2 CPU).

### 3.8 Mise à jour sans interruption

`RollingUpdate` avec `maxSurge: 1` et **`maxUnavailable: 0`** : un Pod de la nouvelle version doit
être *prêt* avant qu'un ancien soit arrêté. Deux détails complètent le dispositif :

- un **`preStop` de 5 s** : à la suppression d'un Pod, Kubernetes retire son adresse du Service en
  parallèle de l'envoi de SIGTERM ; la pause laisse le temps à cette mise à jour de se propager ;
- un **arrêt propre** dans `server.js` : sur SIGTERM, `/readyz` passe à 503, le serveur termine les
  requêtes en cours puis ferme le pool de connexions.

`kubectl rollout undo` revient à la révision précédente (5 révisions conservées).

### 3.9 Sécurité du déploiement

- **Conteneur web (SEC-2)** : `runAsNonRoot: true`, `runAsUser: 1000`, `allowPrivilegeEscalation:
  false`, `readOnlyRootFilesystem: true` (seul `/tmp` est inscriptible, `emptyDir`), toutes les
  capabilities retirées, profil seccomp `RuntimeDefault`. Ce Pod respecte le niveau `restricted` des
  Pod Security Standards.
- **Conteneur PostgreSQL** : l'entrypoint de l'image officielle démarre en root pour préparer le
  volume, puis bascule définitivement sur l'utilisateur `postgres` (uid 70). Nous avons quand même
  appliqué `allowPrivilegeEscalation: false`, une racine en lecture seule (`/var/run/postgresql` et
  `/tmp` en `emptyDir`) et retiré toutes les capabilities sauf les 5 utilisées au démarrage (`CHOWN`,
  `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID`). Configuration testée sur volume neuf et sur données
  existantes.
- **Namespace** : Pod Security Admission en `enforce: baseline` (refus des Pods privilégiés,
  `hostPath`, `hostNetwork`...).
- **Jeton de ServiceAccount** non monté (`automountServiceAccountToken: false`) : aucun Pod n'a
  besoin de l'API Kubernetes.
- **NetworkPolicy (bonus SEC-3)** : refus par défaut de tout trafic entrant dans le namespace, HTTP
  autorisé vers les Pods web, port 5432 autorisé **uniquement** depuis les Pods `tier: web`.
  Nécessite Calico (`minikube start --cni=calico`).

## 4. Analyse de vulnérabilités (bonus DOC-7)

Analyse réalisée avec **Trivy 0.77.0** (`scripts/scan-image.sh`). Les valeurs ci-dessous ont été
mesurées le 11/12/2026, et les niveaux HIGH et CRITICAL ont été **confirmés à l'identique le
14/12/2026** lors de la répétition finale (le script n'analyse que ces deux niveaux).

| Image | CRITICAL | HIGH | MEDIUM | Origine |
|---|---|---|---|---|
| `node:24.24.0-alpine3.25` (image de base, avec npm) | 0 | 22 | 6 | Uniquement dans les paquets embarqués par **npm** : `tar`, `glob`, `minimatch` |
| **`taskboard-web:1.0.0`** (notre image) | **0** | **0** | **0** | npm supprimé de l'étape finale ; dépendances `express` et `pg` saines |
| `postgres:16.16-alpine` | 1 | 25 | 31 | Uniquement dans le binaire **`gosu`** (bibliothèque standard Go 1.24.6) ; paquets Alpine et PostgreSQL sains |

**Commentaire.**

- La suppression de npm dans l'image finale élimine **toutes** les vulnérabilités de l'image de base :
  npm sert à installer les dépendances, pas à exécuter l'application. C'est l'intérêt concret du
  build multi-étapes au-delà de la taille de l'image.
- Pour PostgreSQL, toutes les alertes concernent `gosu`, utilisé une seule fois au démarrage pour
  quitter l'utilisateur root. La faille CRITICAL (CVE-2025-68121) touche la validation des
  certificats du paquet Go `crypto/tls`, que `gosu` n'utilise pas : le risque réel est très faible.
  La correction viendra d'une nouvelle image officielle ; en production, on suivrait les mises à
  jour (Renovate / Dependabot) et on reconstruirait régulièrement.
- La CI rejoue l'analyse à chaque push et **échoue** si une vulnérabilité CRITICAL corrigeable
  apparaît dans notre image.
- L'analyse de configuration (`trivy config`) ne signale rien sur le Dockerfile ni sur le
  Deployment web (hors règle de faible gravité « UID ≤ 10000 »). Sur le StatefulSet, elle signale
  le démarrage en root et les capabilities ajoutées : risque accepté et réduit comme décrit en 3.9.
  Elle signale aussi « données sensibles » dans la ConfigMap, sur les clés `APP_PORT` et `DB_PORT` :
  c'est un faux positif (règle fondée sur le nom des clés ; ce sont des numéros de port). Le mot de
  passe, seule donnée sensible, est bien dans le Secret.

**Résultat du 14/12/2026** : `taskboard-web:1.0.0` → 0 HIGH, 0 CRITICAL ;
`postgres:16.16-alpine` → 26 (25 HIGH, 1 CRITICAL : CVE-2025-68121), toutes dans
`usr/local/bin/gosu`. Sorties complètes : `docs/securite/trivy-taskboard-web-1.0.0.txt` et
`docs/securite/trivy-postgres-16.16-alpine.txt`.

## 5. Protection des secrets en production

Un Secret Kubernetes n'est qu'**encodé** en base64 : toute personne pouvant le lire
(`kubectl get secret -o yaml`) ou accédant à etcd obtient le mot de passe. C'est pourquoi le vrai
Secret n'est jamais versionné. En production, nous ajouterions :

1. **Chiffrement d'etcd au repos** (`EncryptionConfiguration`, idéalement avec un KMS) : les Secrets
   ne sont plus lisibles dans une sauvegarde d'etcd.
2. **RBAC strict** : seuls les comptes de déploiement peuvent lire les Secrets du namespace.
3. **Secrets gérés hors du cluster** : *External Secrets Operator* synchronisant depuis HashiCorp
   Vault ou le gestionnaire du cloud (AWS Secrets Manager, Azure Key Vault...), avec rotation ; ou
   **Sealed Secrets**, qui permet de versionner un Secret chiffré que seul le contrôleur du cluster
   sait déchiffrer.
4. **Moindre privilège côté base** : un utilisateur applicatif distinct du super-utilisateur créé
   par l'image, limité aux droits sur la table `taches`.

## 6. Paramètres à adapter pour un autre environnement

| Paramètre | Ici (minikube) | Cloud / production |
|---|---|---|
| Image | `minikube image load` | Registre (GHCR, ECR...), tag immuable ou digest, `imagePullSecrets` |
| Exposition | NodePort, Ingress auto-signé | Ingress ou `LoadBalancer`, certificats cert-manager / Let's Encrypt |
| Stockage | StorageClass par défaut (hostPath) | `storageClassName` du fournisseur (disques répliqués), sauvegardes planifiées |
| Base | 1 réplica dans le cluster | Base managée ou opérateur (CloudNativePG) avec réplication, sauvegardes, PITR |
| Ressources | Valeurs de démonstration | Ajustées d'après les métriques (Prometheus / Grafana) |
| Disponibilité | 1 nœud | Plusieurs nœuds et zones, `topologySpreadConstraints`, HPA |
| Sécurité | PSA `baseline` | PSA `restricted`, NetworkPolicy en sortie, scans bloquants, signatures d'images |
| Variantes | Un jeu de manifestes | Overlays Kustomize ou chart Helm (dev / recette / prod) |

## 7. Recette

Recette déroulée le **14/12/2026** sur le poste hôte (Windows 11, Docker Desktop, minikube avec
pilote docker et CNI Calico), sur un **cluster vierge** : `minikube delete --all`, `git clone` du
dépôt, `minikube start --cni=calico`, puis `deploy.ps1`. Le trafic a été observé en continu avec
`watch.ps1` (une requête toutes les 0,5 s).

| # | Scénario | Résultat attendu | Résultat obtenu |
|---|---|---|---|
| T1 | `kubectl apply -f k8s/` | Tous les Pods Running/Ready < 2 min | **Conforme** : `db` 1/1 et `web` 2/2 en ~40 s |
| T2 | `minikube service web -n taskboard` | Application dans le navigateur | **Conforme** : page TaskBoard affichée avec le nom du Pod et la version v1.0.0 |
| T3 | Créer 3 tâches | Listées après rafraîchissement | **Conforme** : 3 tâches créées par l'API, listées dans l'API et dans la page |
| T4 | `kubectl delete pod db-0` | Pod recréé, 3 tâches présentes | **Conforme** : `db-0` recréé, même PVC `db-data-db-0` (Bound), toutes les tâches conservées |
| T5 | Supprimer un Pod web | Remplacé, aucune requête en échec | **Conforme** : Pod remplacé en quelques secondes, aucun échec dans `watch.ps1` |
| T6 | `scale statefulset db --replicas=0` | Web 0/1 sans redémarrage, retour à 1/1 | **Conforme** : web 0/1 avec RESTARTS 0, retour à 1/1 après `--replicas=1` |
| T7 | `kubectl get svc` | `db` ClusterIP, aucun NodePort | **Conforme** : `db` et `db-headless` en ClusterIP, seul `web` en NodePort 80:30080 |
| T8 | Recherche de mots de passe | Aucun mot de passe en clair | **Conforme** : 0 occurrence dans `git log -p --all` et `docker history`, pas de `DB_PASSWORD` dans l'image |
| T9 | 1.0.0 → 1.1.0 puis `rollout undo` | Rolling update sans interruption | **Conforme** : 1.0.0 → 1.1.0 → 1.0.0, aucun échec dans `watch.ps1` |

**Bonus vérifiés le même jour :**

- **APP-6** : `watch.ps1` et la page alternent entre les deux Pods web ;
- **K8S-9** : sous charge (boucle `wget` depuis le cluster), le HPA est monté à 73 % pour une cible
  de 70 %, et le Deployment est passé de 2 à 4 réplicas ;
- **SEC-3** : `pg_isready` vers `db:5432` est refusé depuis un Pod sans label (`no response`) et
  accepté depuis le même Pod avec `tier=web` (`accepting connections`) ;
- **DB-7** : sondes `pg_isready` actives sur `db-0` ;
- **DOC-7** : analyse Trivy (section 4).

## 8. Difficultés rencontrées et résolutions

| Difficulté | Cause | Résolution |
|---|---|---|
| Les Pods web redémarraient quand la base s'arrêtait | Événement `error` du pool `pg` non géré : Node.js arrête le processus | Gestionnaire `pool.on('error')` ; liveness indépendante de la base |
| `kubectl apply -f k8s/` aurait écrasé le vrai mot de passe | Le modèle de Secret est un fichier YAML du dossier `k8s/` | Modèle entièrement commenté ; Secret créé par `kubectl create secret` |
| `runAsNonRoot` refusé si l'image déclare `USER node` | Kubernetes ne peut pas vérifier un nom d'utilisateur, seulement un UID | `USER 1000:1000` dans le Dockerfile et `runAsUser: 1000` |
| `initdb` peut refuser un volume non vide | Dossier `lost+found` à la racine de certains volumes | `PGDATA` dans un sous-dossier du PVC |
| Erreur du webhook Ingress au premier déploiement | Contrôleur NGINX pas encore prêt | Attente du contrôleur dans `deploy.sh`, documenté dans le README |
| 22 vulnérabilités HIGH dans l'image | Paquets embarqués par npm dans l'image de base | Suppression de npm dans l'étape finale |
| Le SQL d'initialisation existe en deux copies | Compose lit un fichier, Kubernetes une ConfigMap | Script de vérification `check-db-init-sync.sh` exécuté par la CI |
| Scripts cassés sous Windows | Fins de ligne CRLF, encodage | `.gitattributes` (LF partout), scripts PowerShell en ASCII |
| `minikube start` refusé sur le poste hôte (Hyper-V requiert les droits administrateur) | Ancien cluster créé avec le pilote Hyper-V, incompatible avec le pilote docker | Suppression de la VM Hyper-V en administrateur, puis `minikube delete --all` et cluster recréé avec `--driver=docker` |
| Pods web en `ImagePullBackOff` lors d'un premier essai | Profil minikube non standard : le script ne charge l'image que pour un contexte `minikube*` | `minikube image load` manuel, puis retour au profil par défaut ; documenté dans le README |
| Rapports Trivy illisibles générés sous Windows | `Tee-Object` de Windows PowerShell 5.1 écrit en UTF-16 | Rapports régénérés avec `scan-image.sh` sous Git Bash (UTF-8) |
| `kubectl get hpa,pods -w` refusé | Les versions récentes de kubectl n'acceptent qu'un type de ressource avec `-w` | Commande séparée en `kubectl get hpa -w` dans le README |

## 9. Répartition du travail

| Membre | Partie | Réalisations |
|---|---|---|
| Julien Kupfer | Initialisation et application | Dépôt GitHub, arborescence, application Node.js, tests, schéma |
| Leonard Kassab | Conteneurisation | Dockerfile, `.dockerignore`, Compose, SQL, Trivy, CI |
| Jean-Marc Hedel | Kubernetes : données et configuration | Namespace, ConfigMaps, Secret, StatefulSet, PVC, Services |
| Boris Paly | Kubernetes : application et exposition | Deployment, NodePort, PDB, Ingress, HPA, NetworkPolicy, scripts, README |
| Toute l'équipe | Intégration | Déploiement sur cluster vierge, recette, rapport, répétition de la soutenance |

L'historique Git reflète cette répartition (`git shortlog -sn`).

## 10. Conclusion

TaskBoard est désormais livré sous forme d'image Docker versionnée, légère et sans vulnérabilité
HIGH ou CRITICAL connue, et se déploie de manière reproductible sur un cluster vierge : la
répétition finale a validé les neuf scénarios de recette et les bonus. Les composants sont choisis
selon leur nature (Deployment sans état, StatefulSet avec état), la configuration est entièrement
externalisée, le mot de passe n'existe que dans un Secret, et l'application résiste à la perte de
n'importe quel Pod comme à une mise à jour. Les principales évolutions vers la production
porteraient sur la gestion des secrets (chiffrement, coffre externe), une base managée ou un
opérateur avec sauvegardes, et une chaîne CI/CD publiant les images dans un registre.

## Annexe : versions utilisées

| Outil | Version |
|---|---|
| Système du poste hôte | Windows 11 Pro, Docker Desktop (WSL 2) |
| Docker | client et serveur 28.4.0 |
| minikube | v1.39.0 (pilote docker, CNI Calico) |
| kubectl | client v1.37.2 ; cluster Kubernetes v1.37.0 |
| Git | 2.51.0.windows.1 |
| Trivy | 0.77.0 (conteneur `aquasec/trivy`) |
| Images | `node:24.24.0-alpine3.25`, `postgres:16.16-alpine`, `taskboard-web:1.0.0` et `1.1.0` |