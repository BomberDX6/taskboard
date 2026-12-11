'use strict';

// Client de l'API REST /api/tasks.
// Sécurité : le contenu saisi par l'utilisateur est inséré avec textContent,
// jamais avec innerHTML (pas d'injection de HTML / XSS possible).

const API = '/api/tasks';
const listEl = document.getElementById('tasks');
const emptyEl = document.getElementById('empty');
const counterEl = document.getElementById('counter');
const statusEl = document.getElementById('status');
const form = document.getElementById('new-task');
const input = document.getElementById('titre');

const dateFormat = new Intl.DateTimeFormat('fr-FR', { dateStyle: 'short', timeStyle: 'short' });

function showStatus(message) {
  statusEl.textContent = message;
  statusEl.hidden = false;
}

function clearStatus() {
  statusEl.hidden = true;
  statusEl.textContent = '';
}

async function request(url, options = {}) {
  const response = await fetch(url, {
    ...options,
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
  });
  if (response.status === 204) return null;
  const data = await response.json().catch(() => ({}));
  if (!response.ok) {
    throw new Error(data.erreur || `Erreur ${response.status}`);
  }
  return data;
}

function renderTask(task) {
  const li = document.createElement('li');
  li.className = task.terminee ? 'task done' : 'task';

  const checkbox = document.createElement('input');
  checkbox.type = 'checkbox';
  checkbox.checked = task.terminee;
  checkbox.id = `task-${task.id}`;
  checkbox.setAttribute('aria-label', task.terminee ? 'Marquer comme à faire' : 'Marquer comme terminée');
  checkbox.addEventListener('change', () => toggleTask(task.id, checkbox.checked));

  const label = document.createElement('label');
  label.htmlFor = checkbox.id;
  label.className = 'task-title';
  label.textContent = task.titre;

  const meta = document.createElement('span');
  meta.className = 'task-meta';
  meta.textContent = `#${task.id} · ${dateFormat.format(new Date(task.date_creation))}`;

  const del = document.createElement('button');
  del.type = 'button';
  del.className = 'delete';
  del.textContent = 'Supprimer';
  del.setAttribute('aria-label', `Supprimer la tâche ${task.titre}`);
  del.addEventListener('click', () => deleteTask(task.id));

  li.append(checkbox, label, meta, del);
  return li;
}

function render(tasks) {
  listEl.replaceChildren(...tasks.map(renderTask));
  emptyEl.hidden = tasks.length > 0;
  const done = tasks.filter((t) => t.terminee).length;
  counterEl.textContent = tasks.length ? `${done} / ${tasks.length} terminée(s)` : '';
}

async function loadTasks() {
  try {
    render(await request(API));
    clearStatus();
  } catch (err) {
    showStatus(`Impossible de charger les tâches : ${err.message}`);
  }
}

async function toggleTask(id, terminee) {
  try {
    await request(`${API}/${id}`, { method: 'PATCH', body: JSON.stringify({ terminee }) });
  } catch (err) {
    showStatus(err.message);
  }
  await loadTasks();
}

async function deleteTask(id) {
  try {
    await request(`${API}/${id}`, { method: 'DELETE' });
  } catch (err) {
    showStatus(err.message);
  }
  await loadTasks();
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  const titre = input.value.trim();
  if (!titre) return;
  try {
    await request(API, { method: 'POST', body: JSON.stringify({ titre }) });
    input.value = '';
  } catch (err) {
    showStatus(err.message);
  }
  await loadTasks();
  input.focus();
});

loadTasks();
