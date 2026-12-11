'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { loadConfig } = require('../src/config');

// Valeur aléatoire générée à chaque exécution : aucun mot de passe, même
// fictif, n'est écrit en clair dans le dépôt (scénario T8).
const FAKE_SECRET = randomUUID();

const VALID_ENV = {
  DB_HOST: 'db',
  DB_PORT: '5432',
  DB_NAME: 'taskboard',
  DB_USER: 'taskboard',
  DB_PASSWORD: FAKE_SECRET,
  APP_PORT: '3000',
};

test('lit toute la configuration depuis les variables d\'environnement (APP-3)', () => {
  const config = loadConfig({ ...VALID_ENV, HOSTNAME: 'web-1', APP_VERSION: '1.1.0' });
  assert.equal(config.appPort, 3000);
  assert.deepEqual(config.db, {
    host: 'db', port: 5432, database: 'taskboard', user: 'taskboard', password: FAKE_SECRET,
  });
  assert.equal(config.hostname, 'web-1');
  assert.equal(config.version, '1.1.0');
});

test('refuse de démarrer si une variable obligatoire manque (aucune valeur par défaut)', () => {
  for (const name of Object.keys(VALID_ENV)) {
    const env = { ...VALID_ENV };
    delete env[name];
    assert.throws(() => loadConfig(env), new RegExp(name));
  }
});

test('refuse une variable vide', () => {
  assert.throws(() => loadConfig({ ...VALID_ENV, DB_PASSWORD: '' }), /DB_PASSWORD/);
});

test('refuse un port invalide', () => {
  assert.throws(() => loadConfig({ ...VALID_ENV, APP_PORT: 'abc' }), /APP_PORT/);
  assert.throws(() => loadConfig({ ...VALID_ENV, DB_PORT: '70000' }), /DB_PORT/);
});
