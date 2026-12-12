# syntax=docker/dockerfile:1
# =============================================================================
# Image de l'application web TaskBoard : build multi-étapes (DOC-1, DOC-2, DOC-3)
#
#   deps    : dépendances de PRODUCTION uniquement (npm ci --omit=dev)
#   test    : dépendances de développement + tests unitaires
#             -> n'est JAMAIS copiée dans l'image finale
#   runtime : image finale minimale, sans npm/yarn, utilisateur non-root
#
# Construire l'image :  docker build -t taskboard-web:1.0.0 app/
# Lancer les tests   :  docker build --target test app/
# Nouvelle version   :  docker build --build-arg APP_VERSION=1.1.0 -t taskboard-web:1.1.0 app/
# =============================================================================

# Image officielle légère, version figée (jamais "latest").
ARG NODE_IMAGE=node:24.24.0-alpine3.25

# ---------- Étape 1 : dépendances de production ----------
FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# npm ci : installation reproductible depuis le package-lock.json
# --ignore-scripts : aucun script d'installation tiers exécuté (chaîne d'approvisionnement)
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
 && npm cache clean --force

# ---------- Étape 2 : tests (dépendances de dev) ----------
FROM ${NODE_IMAGE} AS test
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY src ./src
COPY public ./public
COPY test ./test
RUN npm test

# ---------- Étape 3 : image finale ----------
FROM ${NODE_IMAGE} AS runtime

ARG APP_VERSION=1.0.0
LABEL org.opencontainers.image.title="taskboard-web" \
      org.opencontainers.image.description="TaskBoard : API REST et page web de gestion de taches" \
      org.opencontainers.image.version="${APP_VERSION}"

ENV NODE_ENV=production \
    APP_VERSION=${APP_VERSION}

# Réduction de la surface d'attaque : npm, npx, yarn et corepack ne servent
# qu'à installer des paquets, pas à exécuter l'application.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack \
           /usr/local/bin/yarn /usr/local/bin/yarnpkg /opt/yarn-*

WORKDIR /app
# Fichiers appartenant à root, en lecture seule pour l'utilisateur 1000 :
# même compromis, le processus ne peut pas modifier son propre code.
COPY --from=deps /app/node_modules ./node_modules
COPY package.json ./
COPY src ./src
COPY public ./public

# Utilisateur non-root "node" (uid/gid 1000) fourni par l'image officielle.
# Notation numérique : Kubernetes peut ainsi vérifier runAsNonRoot.
USER 1000:1000

EXPOSE 3000

# Utilisé par Docker / Docker Compose (Kubernetes utilise ses propres sondes).
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+process.env.APP_PORT+'/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]

CMD ["node", "src/server.js"]
