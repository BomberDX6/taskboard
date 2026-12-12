-- =============================================================================
-- TaskBoard : schéma initial de la base (exigence DB-5)
--
-- Exécuté automatiquement par l'image officielle PostgreSQL au PREMIER
-- démarrage uniquement (répertoire de données vide), depuis
-- /docker-entrypoint-initdb.d :
--   - Docker Compose : ce fichier est monté depuis db/init/
--   - Kubernetes     : même contenu dans la ConfigMap k8s/12-db-init-configmap.yaml
--
-- Toute modification doit être reportée dans les DEUX fichiers
-- (contrôle automatique : scripts/check-db-init-sync.sh, lancé par la CI).
-- =============================================================================

CREATE TABLE IF NOT EXISTS taches (
    id            INTEGER      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    titre         VARCHAR(200) NOT NULL CHECK (length(trim(titre)) > 0),
    terminee      BOOLEAN      NOT NULL DEFAULT FALSE,
    date_creation TIMESTAMPTZ  NOT NULL DEFAULT now()
);

INSERT INTO taches (titre, terminee) VALUES
    ('Écrire le Dockerfile multi-étapes', TRUE),
    ('Déployer PostgreSQL avec un StatefulSet', TRUE),
    ('Configurer les sondes liveness et readiness', FALSE),
    ('Préparer la démonstration de la soutenance', FALSE);
