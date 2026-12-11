'use strict';

/**
 * Application Express : routes HTTP, validation des entrées, en-têtes de sécurité.
 *
 * L'objet "repo" (accès base) est injecté : en production c'est PostgreSQL
 * (src/db.js), dans les tests unitaires c'est un faux dépôt en mémoire.
 *
 * Routes :
 *   GET    /                  page HTML (affiche le nom du Pod : exigence APP-6)
 *   GET    /healthz           200 si le processus tourne, SANS interroger la base (APP-4)
 *   GET    /readyz            200 si la base répond, 503 sinon (APP-5)
 *   GET    /api/info          nom du Pod + version (utile pour la démo de répartition de charge)
 *   GET    /api/tasks         liste des tâches
 *   POST   /api/tasks         création            { "titre": "..." }
 *   GET    /api/tasks/:id     lecture
 *   PATCH  /api/tasks/:id     mise à jour partielle { "titre"?: "...", "terminee"?: true|false }
 *   PUT    /api/tasks/:id     remplacement          { "titre": "...", "terminee": true|false }
 *   DELETE /api/tasks/:id     suppression
 */

const fs = require('node:fs');
const path = require('node:path');
const express = require('express');

const TITRE_MAX = 200;
const INDEX_TEMPLATE = fs.readFileSync(path.join(__dirname, 'views', 'index.html'), 'utf8');

const SECURITY_HEADERS = {
  'Content-Security-Policy':
    "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; " +
    "object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'",
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY',
  'Referrer-Policy': 'no-referrer',
  'Cross-Origin-Opener-Policy': 'same-origin',
};

// Codes d'erreur signifiant « base de données injoignable » -> 503 plutôt que 500.
const DB_UNAVAILABLE_CODES = new Set([
  'ECONNREFUSED', 'ECONNRESET', 'ENOTFOUND', 'EAI_AGAIN', 'ETIMEDOUT', 'EHOSTUNREACH',
  '57P01', '57P02', '57P03', // admin_shutdown, crash_shutdown, cannot_connect_now
]);

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function escapeHtml(value) {
  const map = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
  return String(value).replace(/[&<>"']/g, (c) => map[c]);
}

function parseId(raw) {
  if (!/^[1-9]\d{0,9}$/.test(raw)) return null;
  const id = Number(raw);
  return id <= 2147483647 ? id : null; // limite d'un INTEGER PostgreSQL
}

function requireId(req) {
  const id = parseId(req.params.id);
  if (id === null) throw new HttpError(400, "L'identifiant doit être un entier positif.");
  return id;
}

function validateTitre(value) {
  if (typeof value !== 'string') throw new HttpError(400, 'Le champ "titre" (texte) est obligatoire.');
  const titre = value.trim();
  if (titre.length === 0) throw new HttpError(400, 'Le titre ne peut pas être vide.');
  if (titre.length > TITRE_MAX) throw new HttpError(400, `Le titre ne doit pas dépasser ${TITRE_MAX} caractères.`);
  return titre;
}

function validateTerminee(value) {
  if (typeof value !== 'boolean') throw new HttpError(400, 'Le champ "terminee" doit valoir true ou false.');
  return value;
}

function isDbUnavailable(err) {
  return (
    DB_UNAVAILABLE_CODES.has(err.code) ||
    /timeout|terminat|Connection terminated|connect/i.test(err.message || '')
  );
}

function createApp({ repo, info, isShuttingDown = () => false, logger = console }) {
  const app = express();
  app.disable('x-powered-by');

  // En-têtes de sécurité sur toutes les réponses.
  app.use((req, res, next) => {
    res.set(SECURITY_HEADERS);
    next();
  });

  // Journal d'accès minimal (les sondes Kubernetes sont exclues pour ne pas noyer les logs).
  app.use((req, res, next) => {
    if (req.path === '/healthz' || req.path === '/readyz') return next();
    const start = process.hrtime.bigint();
    res.on('finish', () => {
      const ms = Number(process.hrtime.bigint() - start) / 1e6;
      logger.log(`${new Date().toISOString()} ${req.method} ${req.originalUrl} ${res.statusCode} ${ms.toFixed(1)}ms`);
    });
    next();
  });

  app.use(express.json({ limit: '10kb' }));

  // ---------- Sondes de santé ----------

  // Liveness : le processus répond. Ne dépend PAS de la base, sinon une panne
  // de la base ferait redémarrer en boucle tous les Pods web (scénario T6).
  app.get('/healthz', (req, res) => {
    res.status(200).json({ status: 'ok' });
  });

  // Readiness : le Pod ne reçoit du trafic que si la base est joignable.
  app.get('/readyz', async (req, res) => {
    if (isShuttingDown()) return res.status(503).json({ status: 'arret-en-cours' });
    try {
      await repo.ping();
      res.status(200).json({ status: 'ready' });
    } catch (err) {
      res.status(503).json({ status: 'base-indisponible' });
    }
  });

  // ---------- Page d'accueil ----------

  app.get('/', (req, res) => {
    const html = INDEX_TEMPLATE
      .replaceAll('{{HOSTNAME}}', escapeHtml(info.hostname))
      .replaceAll('{{VERSION}}', escapeHtml(info.version));
    // "Connection: close" : chaque rafraîchissement ouvre une nouvelle connexion TCP,
    // le Service Kubernetes peut donc l'envoyer vers un autre Pod (démo APP-6).
    res.set({ 'Cache-Control': 'no-store', Connection: 'close', 'X-Served-By': info.hostname });
    res.type('html').send(html);
  });

  app.use('/static', express.static(path.join(__dirname, '..', 'public'), { index: false }));

  app.get('/api/info', (req, res) => {
    res.set('Cache-Control', 'no-store');
    res.json({ pod: info.hostname, version: info.version });
  });

  // ---------- API REST /api/tasks ----------

  app.get('/api/tasks', async (req, res) => {
    res.json(await repo.list());
  });

  app.post('/api/tasks', async (req, res) => {
    const titre = validateTitre(req.body && req.body.titre);
    const task = await repo.create(titre);
    res.status(201).location(`/api/tasks/${task.id}`).json(task);
  });

  app.get('/api/tasks/:id', async (req, res) => {
    const task = await repo.get(requireId(req));
    if (!task) throw new HttpError(404, 'Tâche introuvable.');
    res.json(task);
  });

  app.patch('/api/tasks/:id', async (req, res) => {
    const id = requireId(req);
    const body = req.body || {};
    const changes = {};
    if (body.titre !== undefined) changes.titre = validateTitre(body.titre);
    if (body.terminee !== undefined) changes.terminee = validateTerminee(body.terminee);
    if (Object.keys(changes).length === 0) {
      throw new HttpError(400, 'Rien à modifier : fournissez "titre" et/ou "terminee".');
    }
    const task = await repo.update(id, changes);
    if (!task) throw new HttpError(404, 'Tâche introuvable.');
    res.json(task);
  });

  app.put('/api/tasks/:id', async (req, res) => {
    const id = requireId(req);
    const body = req.body || {};
    const task = await repo.update(id, {
      titre: validateTitre(body.titre),
      terminee: validateTerminee(body.terminee),
    });
    if (!task) throw new HttpError(404, 'Tâche introuvable.');
    res.json(task);
  });

  app.delete('/api/tasks/:id', async (req, res) => {
    const deleted = await repo.remove(requireId(req));
    if (!deleted) throw new HttpError(404, 'Tâche introuvable.');
    res.status(204).end();
  });

  // ---------- Erreurs ----------

  app.use((req, res) => {
    res.status(404).json({ erreur: 'Ressource introuvable.' });
  });

  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    if (err instanceof HttpError) {
      return res.status(err.status).json({ erreur: err.message });
    }
    // Erreurs du parseur JSON (corps invalide, trop gros...)
    if (err.type && Number.isInteger(err.status) && err.status >= 400 && err.status < 500) {
      return res.status(err.status).json({ erreur: 'Requête invalide (JSON attendu, 10 ko maximum).' });
    }
    if (isDbUnavailable(err)) {
      logger.error(`[db] ${err.message}`);
      return res.status(503).json({ erreur: 'Base de données indisponible, réessayez dans un instant.' });
    }
    logger.error(err);
    // Aucun détail interne (pile d'appels, SQL) n'est renvoyé au client.
    res.status(500).json({ erreur: 'Erreur interne du serveur.' });
  });

  return app;
}

module.exports = { createApp, escapeHtml, parseId };
