'use strict';

/**
 * Configuration de l'application (exigence APP-3).
 *
 * TOUTE la configuration vient des variables d'environnement : aucune valeur
 * par défaut n'est codée en dur pour la base de données ou le port.
 * Si une variable manque, l'application refuse de démarrer avec un message
 * explicite plutôt que de partir avec une valeur implicite.
 *
 *   - Docker Compose : variables définies dans compose.yaml + fichier .env (non versionné)
 *   - Kubernetes     : ConfigMap "web-config" + Secret "db-credentials"
 */

const os = require('node:os');

const REQUIRED_VARS = ['DB_HOST', 'DB_PORT', 'DB_NAME', 'DB_USER', 'DB_PASSWORD', 'APP_PORT'];

function parsePort(name, raw) {
  const value = String(raw).trim();
  if (!/^\d+$/.test(value)) {
    throw new Error(`${name} doit être un numéro de port (reçu : "${value}")`);
  }
  const port = Number(value);
  if (port < 1 || port > 65535) {
    throw new Error(`${name} doit être compris entre 1 et 65535 (reçu : ${port})`);
  }
  return port;
}

function loadConfig(env = process.env) {
  const missing = REQUIRED_VARS.filter((name) => env[name] === undefined || String(env[name]).trim() === '');
  if (missing.length > 0) {
    throw new Error(
      `variable(s) d'environnement manquante(s) : ${missing.join(', ')}. ` +
        'En local : copiez .env.example vers .env. Sur Kubernetes : vérifiez la ConfigMap "web-config" et le Secret "db-credentials".'
    );
  }

  return {
    appPort: parsePort('APP_PORT', env.APP_PORT),
    db: {
      host: env.DB_HOST.trim(),
      port: parsePort('DB_PORT', env.DB_PORT),
      database: env.DB_NAME.trim(),
      user: env.DB_USER.trim(),
      password: env.DB_PASSWORD, // jamais journalisé
    },
    // Informations d'affichage (pas de la configuration métier) :
    // APP_VERSION est fixée au build de l'image (--build-arg APP_VERSION=1.1.0),
    // HOSTNAME est fourni par Docker/Kubernetes (= nom du Pod).
    version: env.APP_VERSION || 'dev',
    hostname: env.HOSTNAME || os.hostname(),
  };
}

module.exports = { loadConfig, REQUIRED_VARS };
