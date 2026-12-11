'use strict';

/**
 * Point d'entrée : lit la configuration, ouvre le pool PostgreSQL,
 * démarre le serveur HTTP et gère l'arrêt propre (SIGTERM envoyé par
 * Kubernetes lors d'un rolling update ou d'une suppression de Pod).
 */

const http = require('node:http');
const { loadConfig } = require('./config');
const { createRepository } = require('./db');
const { createApp } = require('./app');

let config;
try {
  config = loadConfig(process.env);
} catch (err) {
  console.error(`[config] Démarrage impossible : ${err.message}`);
  process.exit(1);
}

const repo = createRepository(config.db);
let shuttingDown = false;

const app = createApp({
  repo,
  info: { hostname: config.hostname, version: config.version },
  isShuttingDown: () => shuttingDown,
});

const server = http.createServer(app);

server.on('error', (err) => {
  console.error(`[taskboard] Impossible d'écouter sur le port ${config.appPort} : ${err.message}`);
  process.exit(1);
});

server.listen(config.appPort, '0.0.0.0', () => {
  console.log(`[taskboard] version ${config.version} à l'écoute sur le port ${config.appPort} (pod ${config.hostname})`);
  // Vérification non bloquante : l'application démarre même si la base est absente ;
  // /readyz renverra 503 tant qu'elle ne sera pas joignable.
  repo
    .ping()
    .then(() => console.log(`[db] connexion OK (${config.db.host}:${config.db.port}/${config.db.database})`))
    .catch((err) => console.warn(`[db] base injoignable au démarrage (${err.message}) : /readyz renverra 503 jusqu'à son retour`));
});

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(`[taskboard] ${signal} reçu : arrêt propre (fin des requêtes en cours)...`);

  server.close(async () => {
    await repo.close().catch(() => {});
    console.log('[taskboard] arrêt terminé');
    process.exit(0);
  });
  server.closeIdleConnections();

  // Filet de sécurité : Kubernetes enverra SIGKILL après terminationGracePeriodSeconds (30 s).
  setTimeout(() => {
    console.error('[taskboard] arrêt forcé après 10 s');
    process.exit(1);
  }, 10000).unref();
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
