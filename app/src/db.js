'use strict';

/**
 * Accès à PostgreSQL : pool de connexions + requêtes SQL paramétrées
 * (jamais de concaténation de chaînes : protection contre l'injection SQL).
 *
 * Table "taches" (créée par le script d'initialisation, exigence DB-5) :
 *   id SERIAL, titre VARCHAR(200), terminee BOOLEAN, date_creation TIMESTAMPTZ
 */

const { Pool } = require('pg');

const COLUMNS = 'id, titre, terminee, date_creation';

function createRepository(dbConfig, logger = console) {
  const pool = new Pool({
    host: dbConfig.host,
    port: dbConfig.port,
    database: dbConfig.database,
    user: dbConfig.user,
    password: dbConfig.password,
    max: 10,
    // Échouer vite quand la base est absente : /readyz doit répondre
    // avant l'expiration de la readinessProbe (timeoutSeconds: 3).
    connectionTimeoutMillis: 2000,
    idleTimeoutMillis: 30000,
    query_timeout: 5000,
    application_name: 'taskboard-web',
  });

  // INDISPENSABLE : quand la base disparaît (scénarios T4 et T6), les connexions
  // inactives du pool émettent un événement "error". Sans ce gestionnaire,
  // Node.js arrêterait le processus et le Pod web redémarrerait en boucle.
  pool.on('error', (err) => {
    logger.error(`[db] connexion inactive perdue : ${err.message}`);
  });

  return {
    /** Vérifie que la base répond (utilisé par /readyz). */
    async ping() {
      await pool.query({ text: 'SELECT 1', query_timeout: 2000 });
    },

    async list() {
      const { rows } = await pool.query(`SELECT ${COLUMNS} FROM taches ORDER BY id`);
      return rows;
    },

    async get(id) {
      const { rows } = await pool.query(`SELECT ${COLUMNS} FROM taches WHERE id = $1`, [id]);
      return rows[0] || null;
    },

    async create(titre) {
      const { rows } = await pool.query(
        `INSERT INTO taches (titre) VALUES ($1) RETURNING ${COLUMNS}`,
        [titre]
      );
      return rows[0];
    },

    /** Mise à jour partielle : un champ absent (null) garde sa valeur actuelle. */
    async update(id, { titre = null, terminee = null }) {
      const { rows } = await pool.query(
        `UPDATE taches
            SET titre = COALESCE($2, titre),
                terminee = COALESCE($3, terminee)
          WHERE id = $1
        RETURNING ${COLUMNS}`,
        [id, titre, terminee]
      );
      return rows[0] || null;
    },

    async remove(id) {
      const { rowCount } = await pool.query('DELETE FROM taches WHERE id = $1', [id]);
      return rowCount > 0;
    },

    async close() {
      await pool.end();
    },
  };
}

module.exports = { createRepository };
