'use strict';

// Tests unitaires de l'API : la base est remplacée par un dépôt en mémoire,
// les tests tournent donc sans PostgreSQL (npm test, et étape "test" du Dockerfile).

const { test, describe, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const request = require('supertest');
const { createApp } = require('../src/app');

function createMemoryRepo() {
  let tasks = [];
  let nextId = 1;
  return {
    healthy: true,
    async ping() {
      if (!this.healthy) throw Object.assign(new Error('connect ECONNREFUSED'), { code: 'ECONNREFUSED' });
    },
    async list() { return tasks; },
    async get(id) { return tasks.find((t) => t.id === id) || null; },
    async create(titre) {
      const task = { id: nextId++, titre, terminee: false, date_creation: new Date().toISOString() };
      tasks.push(task);
      return task;
    },
    async update(id, { titre = null, terminee = null }) {
      const task = tasks.find((t) => t.id === id);
      if (!task) return null;
      if (titre !== null) task.titre = titre;
      if (terminee !== null) task.terminee = terminee;
      return task;
    },
    async remove(id) {
      const before = tasks.length;
      tasks = tasks.filter((t) => t.id !== id);
      return tasks.length < before;
    },
  };
}

const silentLogger = { log() {}, error() {}, warn() {} };

describe('TaskBoard API', () => {
  let repo;
  let app;
  let shuttingDown;

  beforeEach(() => {
    repo = createMemoryRepo();
    shuttingDown = false;
    app = createApp({
      repo,
      info: { hostname: 'web-7d9f-abcde', version: '1.0.0' },
      isShuttingDown: () => shuttingDown,
      logger: silentLogger,
    });
  });

  test('GET /healthz renvoie 200 même si la base est indisponible (APP-4)', async () => {
    repo.healthy = false;
    const res = await request(app).get('/healthz');
    assert.equal(res.status, 200);
  });

  test('GET /readyz renvoie 200 si la base répond (APP-5)', async () => {
    const res = await request(app).get('/readyz');
    assert.equal(res.status, 200);
  });

  test('GET /readyz renvoie 503 si la base est indisponible (APP-5)', async () => {
    repo.healthy = false;
    const res = await request(app).get('/readyz');
    assert.equal(res.status, 503);
  });

  test("GET /readyz renvoie 503 pendant l'arrêt du Pod", async () => {
    shuttingDown = true;
    const res = await request(app).get('/readyz');
    assert.equal(res.status, 503);
  });

  test('CRUD complet sur /api/tasks (APP-1, APP-2)', async () => {
    const created = await request(app).post('/api/tasks').send({ titre: '  Écrire le Dockerfile  ' });
    assert.equal(created.status, 201);
    assert.equal(created.headers.location, `/api/tasks/${created.body.id}`);
    assert.deepEqual(Object.keys(created.body).sort(), ['date_creation', 'id', 'terminee', 'titre']);
    assert.equal(created.body.titre, 'Écrire le Dockerfile');
    assert.equal(created.body.terminee, false);

    const id = created.body.id;
    assert.equal((await request(app).get('/api/tasks')).body.length, 1);
    assert.equal((await request(app).get(`/api/tasks/${id}`)).body.titre, 'Écrire le Dockerfile');

    const patched = await request(app).patch(`/api/tasks/${id}`).send({ terminee: true });
    assert.equal(patched.status, 200);
    assert.equal(patched.body.terminee, true);

    const put = await request(app).put(`/api/tasks/${id}`).send({ titre: 'Renommée', terminee: false });
    assert.equal(put.status, 200);
    assert.equal(put.body.titre, 'Renommée');

    assert.equal((await request(app).delete(`/api/tasks/${id}`)).status, 204);
    assert.equal((await request(app).get(`/api/tasks/${id}`)).status, 404);
  });

  test('validation des entrées : 400 sur titre vide, trop long ou terminee non booléen', async () => {
    assert.equal((await request(app).post('/api/tasks').send({ titre: '   ' })).status, 400);
    assert.equal((await request(app).post('/api/tasks').send({})).status, 400);
    assert.equal((await request(app).post('/api/tasks').send({ titre: 'x'.repeat(201) })).status, 400);
    const { body } = await request(app).post('/api/tasks').send({ titre: 'ok' });
    assert.equal((await request(app).patch(`/api/tasks/${body.id}`).send({ terminee: 'oui' })).status, 400);
    assert.equal((await request(app).patch(`/api/tasks/${body.id}`).send({})).status, 400);
  });

  test('identifiants invalides -> 400, inexistants -> 404', async () => {
    assert.equal((await request(app).get('/api/tasks/abc')).status, 400);
    assert.equal((await request(app).get('/api/tasks/0')).status, 400);
    assert.equal((await request(app).get('/api/tasks/99999999999')).status, 400);
    assert.equal((await request(app).delete('/api/tasks/42')).status, 404);
  });

  test('JSON invalide -> 400 sans détail interne', async () => {
    const res = await request(app).post('/api/tasks').set('Content-Type', 'application/json').send('{"titre":');
    assert.equal(res.status, 400);
    assert.ok(!JSON.stringify(res.body).includes('SyntaxError'));
  });

  test('base indisponible pendant une requête API -> 503', async () => {
    repo.list = async () => {
      throw Object.assign(new Error('connect ECONNREFUSED 10.0.0.1:5432'), { code: 'ECONNREFUSED' });
    };
    const res = await request(app).get('/api/tasks');
    assert.equal(res.status, 503);
  });

  test("la page d'accueil affiche le nom du Pod et la version (APP-6)", async () => {
    const res = await request(app).get('/');
    assert.equal(res.status, 200);
    assert.match(res.text, /web-7d9f-abcde/);
    assert.match(res.text, /v1\.0\.0/);
    assert.equal(res.headers['x-served-by'], 'web-7d9f-abcde');
  });

  test("le nom d'hôte est échappé dans la page (pas d'injection HTML)", async () => {
    const xssApp = createApp({
      repo,
      info: { hostname: '<script>alert(1)</script>', version: '1.0.0' },
      logger: silentLogger,
    });
    const res = await request(xssApp).get('/');
    assert.ok(!res.text.includes('<script>alert(1)</script>'));
    assert.ok(res.text.includes('&lt;script&gt;'));
  });

  test('en-têtes de sécurité présents, X-Powered-By absent', async () => {
    const res = await request(app).get('/api/tasks');
    assert.match(res.headers['content-security-policy'], /default-src 'self'/);
    assert.equal(res.headers['x-content-type-options'], 'nosniff');
    assert.equal(res.headers['x-frame-options'], 'DENY');
    assert.equal(res.headers['x-powered-by'], undefined);
  });

  test('fichiers statiques servis sous /static', async () => {
    const res = await request(app).get('/static/app.js');
    assert.equal(res.status, 200);
    assert.match(res.headers['content-type'], /javascript/);
  });
});
