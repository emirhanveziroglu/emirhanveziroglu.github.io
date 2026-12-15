/* Bluff Club client.
 *
 * The browser never decides anything on its own: every action is a call to a
 * database function, and the screen is redrawn from the state the server
 * returns. Updates arrive three ways, so a flaky connection never leaves a
 * phone stuck:
 *   1. Supabase Realtime pings the moment anything in the game changes,
 *   2. a steady poll (every 2-4 s) that also tells the server "I'm here",
 *   3. a refresh as soon as the visible timer runs out or the tab wakes up.
 */
(() => {
  'use strict';

  const cfg = window.BLUFF_CONFIG;
  const sb = window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const $app = document.getElementById('app');
  const $net = document.getElementById('net');
  const $toast = document.getElementById('toast');

  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const $ = (sel, root = document) => root.querySelector(sel);

  // ------------------------------------------------------------- server

  class GameError extends Error {
    constructor(message, code) { super(message); this.code = code; }
  }

  async function rpc(fn, args, { retries = 0 } = {}) {
    for (let attempt = 0; ; attempt++) {
      let res;
      try {
        res = await sb.rpc(fn, args);
      } catch (e) {
        res = { error: { message: String(e && e.message || e), network: true } };
      }
      if (!res.error) return res.data;
      const raw = res.error.message || 'Something went wrong.';
      const network = res.error.network || (!res.error.code && /fetch|network|load failed|timed? ?out|abort/i.test(raw));
      if (network) {
        if (attempt < retries) { await sleep(350 * 2 ** attempt); continue; }
        throw new GameError('Connection problem. Check your internet and try again.', 'NET');
      }
      const m = raw.match(/^([A-Z_]+): ([\s\S]*)$/);
      throw new GameError(m ? m[2] : raw, m ? m[1] : res.error.code);
    }
  }

  // ------------------------------------------------------------ storage

  const store = {
    get session() { try { return JSON.parse(localStorage.getItem('bluff:session')); } catch { return null; } },
    set session(v) { v ? localStorage.setItem('bluff:session', JSON.stringify(v)) : localStorage.removeItem('bluff:session'); },
    get name() { return localStorage.getItem('bluff:name') || ''; },
    set name(v) { localStorage.setItem('bluff:name', v); },
    get admin() { return sessionStorage.getItem('bluff:admin'); },
    set admin(v) { v ? sessionStorage.setItem('bluff:admin', v) : sessionStorage.removeItem('bluff:admin'); },
  };

  // ----------------------------------------------------------------- ui

  let toastTimer;
  function toast(msg, bad = false) {
    $toast.textContent = msg;
    $toast.className = 'toast' + (bad ? ' bad' : '');
    $toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { $toast.hidden = true; }, 3800);
  }

  // Disable a button while its action runs; show server errors as a toast.
  async function act(btn, fn) {
    if (btn) btn.disabled = true;
    try { return await fn(); } catch (e) {
      if (e && e.code === 'BAD_PASSWORD') { store.admin = null; Admin.show('Your admin session has expired. Log in again.'); return; }
      if (e && e.code === 'NOT_IN_GAME') { leaveToHome(e.message); return; }
      toast(e && e.message || 'Something went wrong.', true);
    } finally { if (btn && btn.isConnected) btn.disabled = false; }
  }

  function inviteLink(code) {
    return `${location.origin}${location.pathname}#/join/${code}`;
  }

  async function shareInvite(code) {
    const url = inviteLink(code);
    if (navigator.share && matchMedia('(pointer: coarse)').matches) {
      try { await navigator.share({ title: 'Bluff Club', text: `Join my Bluff Club game with code ${code}`, url }); return; } catch { /* cancelled */ }
    }
    try { await navigator.clipboard.writeText(url); toast('Invite link copied'); }
    catch { prompt('Copy this invite link:', url); }
  }

  const SUITS = ['♠', '♥', '♦', '♣'];
  const TILTS = [-1.6, 1.2, -0.8, 1.8, -1.3, 0.9, -2, 1.4, -0.6, 1.6, -1.1];

  // ------------------------------------------------------------- router

  function route() {
    Game.stop();
    const [page, arg] = location.hash.replace(/^#\/?/, '').split('/');
    document.body.scrollTop = 0; window.scrollTo(0, 0);
    if (page === 'admin') return Admin.show();
    if (page === 'play') return Game.start();
    return Home.show(page === 'join' ? (arg || '') : '');
  }

  function leaveToHome(msg) {
    store.session = null;
    Game.stop();
    if (msg) toast(msg, true);
    if (location.hash === '#/' || location.hash === '') route(); else location.hash = '#/';
  }

  // =============================================================== HOME

  const Home = {
    show(prefill) {
      $app.className = 'app';
      const ses = store.session;
      $app.innerHTML = `
        <div class="stack-lg">
          <div class="home-top stack-lg">
            <h1 class="mark">Bluff<span>Club</span></h1>
            <p class="tagline">Write a fake answer. Find the real one. Fool your friends.</p>
          </div>
          ${ses ? `
          <div class="panel row spread">
            <div><strong>You're in game ${esc(ses.code)}</strong><div class="muted small">as ${esc(ses.name)}</div></div>
            <button class="btn" id="rejoin">Rejoin</button>
          </div>` : ''}
          <form id="join" class="panel stack" autocomplete="off">
            <h2>Join a game</h2>
            <div class="field">
              <label for="code">Game code</label>
              <input id="code" class="code-input" type="text" maxlength="4" inputmode="text"
                     autocapitalize="characters" spellcheck="false" placeholder="ABCD" value="${esc(prefill.toUpperCase())}" required>
            </div>
            <div class="field">
              <label for="name">Your name</label>
              <input id="name" type="text" maxlength="20" placeholder="What should we call you?" value="${esc(store.name)}" required>
            </div>
            <p class="error-text" id="joinErr" hidden></p>
            <button class="btn block" type="submit" id="joinBtn">Join game</button>
          </form>
          <p class="center"><a class="linkish" href="#/admin">Host a game</a></p>
        </div>`;

      const rejoin = $('#rejoin');
      if (rejoin) rejoin.onclick = () => { location.hash = '#/play'; };
      const codeEl = $('#code');
      codeEl.oninput = () => { codeEl.value = codeEl.value.toUpperCase().replace(/[^A-Z]/g, ''); };
      (prefill ? $('#name') : codeEl).focus({ preventScroll: true });

      $('#join').onsubmit = async (ev) => {
        ev.preventDefault();
        const err = $('#joinErr');
        err.hidden = true;
        const code = codeEl.value.trim().toUpperCase();
        const name = $('#name').value.trim();
        if (code.length !== 4) { err.textContent = 'Game codes are 4 letters.'; err.hidden = false; return; }
        if (!name) { err.textContent = 'Enter your name.'; err.hidden = false; return; }
        const btn = $('#joinBtn');
        btn.disabled = true;
        try {
          const r = await rpc('bluff_join', { p_code: code, p_name: name });
          store.name = name;
          store.session = { code: r.code, token: r.token, name };
          if (r.rejoined) toast('Welcome back! Your score is safe.');
          location.hash = '#/play';
        } catch (e) {
          err.textContent = e.message; err.hidden = false;
        } finally { btn.disabled = false; }
      };
    },
  };

  // ============================================================== ADMIN

  const Admin = {
    tab: 'new',
    data: null,
    deck: null,       // deck being edited
    questions: [],
    editingQ: null,

    async show(message) {
      $app.className = 'app wide';
      if (!store.admin) return this.login(message);
      $app.innerHTML = `<p class="waiting" style="margin-top:40px">Loading…</p>`;
      try {
        this.data = await rpc('bluff_admin_overview', { p_password: store.admin }, { retries: 2 });
      } catch (e) {
        if (e.code === 'BAD_PASSWORD') { store.admin = null; return this.login('That password did not work.'); }
        $app.innerHTML = `<div class="stack" style="margin-top:40px"><p class="error-text">${esc(e.message)}</p>
          <button class="btn" id="retry">Try again</button></div>`;
        $('#retry').onclick = () => this.show();
        return;
      }
      this.render();
    },

    login(message) {
      $app.className = 'app';
      $app.innerHTML = `
        <header class="gbar"><a class="mini-mark" href="#/">Bluff <b>Club</b></a></header>
        <form id="login" class="panel stack" style="margin-top:30px">
          <h2>Host login</h2>
          <p class="muted">Only the host can create games and edit decks.</p>
          <div class="field">
            <label for="pw">Admin password</label>
            <input id="pw" type="password" autocomplete="current-password" required>
          </div>
          <p class="error-text" id="loginErr" ${message ? '' : 'hidden'}>${esc(message || '')}</p>
          <button class="btn block" id="loginBtn">Log in</button>
        </form>
        <p class="center" style="margin-top:18px"><a class="linkish" href="#/">Back to joining a game</a></p>`;
      $('#pw').focus();
      $('#login').onsubmit = async (ev) => {
        ev.preventDefault();
        const btn = $('#loginBtn');
        btn.disabled = true;
        try {
          await rpc('bluff_admin_check', { p_password: $('#pw').value });
          store.admin = $('#pw').value;
          this.show();
        } catch (e) {
          const el = $('#loginErr'); el.textContent = e.message; el.hidden = false;
          btn.disabled = false;
        }
      };
    },

    render() {
      $app.innerHTML = `
        <header class="gbar">
          <a class="mini-mark" href="#/">Bluff <b>Club</b></a>
          <button class="linkish" id="logout">Log out</button>
        </header>
        <h2>Host</h2>
        <div class="tabs" role="tablist">
          <button role="tab" data-tab="new" aria-selected="${this.tab === 'new'}">New game</button>
          <button role="tab" data-tab="decks" aria-selected="${this.tab === 'decks'}">Decks</button>
          <button role="tab" data-tab="settings" aria-selected="${this.tab === 'settings'}">Settings</button>
        </div>
        <section id="tabbody"></section>`;
      $('#logout').onclick = () => { store.admin = null; location.hash = '#/'; };
      $app.querySelectorAll('[data-tab]').forEach((b) => {
        b.onclick = () => { this.tab = b.dataset.tab; this.deck = null; this.render(); };
      });
      const body = $('#tabbody');
      if (this.tab === 'new') this.renderNew(body);
      else if (this.tab === 'decks') this.deck ? this.renderDeck(body) : this.renderDecks(body);
      else this.renderSettings(body);
    },

    // ---------------------------------------------------- new game tab
    renderNew(body) {
      const d = this.data.defaults;
      const games = this.data.games;
      const statusLabel = { lobby: 'In the lobby', writing: 'Writing answers', voting: 'Voting', reveal: 'Showing results' };
      body.innerHTML = `
        <div class="stack-lg">
          ${games.length ? `
          <div class="stack">
            <h3>Running games</h3>
            <ul class="gamelist">
              ${games.map((g) => `
                <li>
                  <b>${esc(g.code)}</b>
                  <span class="grow muted small">${esc(statusLabel[g.status] || g.status)}${g.round ? `, round ${g.round} of ${g.total_rounds}` : ''}, ${g.players} player${g.players === 1 ? '' : 's'}</span>
                  <span class="acts">
                    <button class="btn small" data-open="${esc(g.code)}">Open as host</button>
                    <button class="btn small danger" data-end="${esc(g.code)}">End</button>
                  </span>
                </li>`).join('')}
            </ul>
          </div>` : ''}

          <form id="newGame" class="stack-lg">
            <div class="field">
              <label for="hostName">Your player name</label>
              <input id="hostName" type="text" maxlength="20" value="${esc(store.name)}" required>
            </div>

            <div class="stack">
              <h3>Decks</h3>
              <p class="muted small">Questions are drawn at random from every deck you tick.</p>
              <div class="deckpick">
                ${this.data.decks.map((dk) => `
                  <label class="deckopt">
                    <input type="checkbox" name="deck" value="${dk.id}" ${dk.questions ? 'checked' : 'disabled'}>
                    <span class="em" aria-hidden="true">${esc(dk.emoji)}</span>
                    <span><strong>${esc(dk.name)}</strong>
                      <span class="muted small">${dk.questions} question${dk.questions === 1 ? '' : 's'}${dk.opinion && dk.opinion < dk.questions ? `, ${dk.opinion} opinion` : ''}${dk.opinion && dk.opinion === dk.questions ? ', no right answers' : ''}</span></span>
                  </label>`).join('')}
              </div>
            </div>

            <div class="stack">
              <h3>Game length</h3>
              <div class="grid-2">
                ${this.numField('rounds', 'Rounds', d.rounds, 1, 30)}
                ${this.numField('write_secs', 'Writing time (s)', d.write_secs, 15, 300)}
                ${this.numField('vote_secs', 'Voting time (s)', d.vote_secs, 10, 180)}
                ${this.numField('reveal_secs', 'Results time (s)', d.reveal_secs, 5, 60)}
              </div>
              <p class="muted small">Each phase ends early as soon as everyone has answered or voted.</p>
            </div>

            <details class="stack">
              <summary>Scoring</summary>
              <div class="grid-2" style="margin-top:12px">
                ${this.numField('pts_truth', 'Points for finding the truth', d.pts_truth, 0, 10)}
                ${this.numField('pts_fool', 'Points per friend fooled', d.pts_fool, 0, 10)}
              </div>
            </details>

            <button class="btn block" id="createBtn">Create game</button>
          </form>
        </div>`;

      body.querySelectorAll('[data-open]').forEach((b) => {
        b.onclick = () => act(b, async () => {
          const r = await rpc('bluff_admin_host_token', { p_password: store.admin, p_code: b.dataset.open });
          store.session = { code: r.code, token: r.token, name: store.name || 'Host' };
          location.hash = '#/play';
        });
      });
      body.querySelectorAll('[data-end]').forEach((b) => {
        b.onclick = () => {
          if (!confirm(`End game ${b.dataset.end} for everyone?`)) return;
          act(b, async () => {
            await rpc('bluff_admin_end_game', { p_password: store.admin, p_code: b.dataset.end });
            toast(`Game ${b.dataset.end} ended`);
            this.show();
          });
        };
      });

      $('#newGame').onsubmit = (ev) => {
        ev.preventDefault();
        const name = $('#hostName').value.trim();
        const decks = [...body.querySelectorAll('input[name=deck]:checked')].map((i) => i.value);
        if (!name) return toast('Enter your player name.', true);
        if (!decks.length) return toast('Tick at least one deck.', true);
        const opts = { deck_ids: decks };
        ['rounds', 'write_secs', 'vote_secs', 'reveal_secs', 'pts_truth', 'pts_fool']
          .forEach((k) => { opts[k] = Number($(`#f_${k}`).value); });
        act($('#createBtn'), async () => {
          const r = await rpc('bluff_admin_create_game', { p_password: store.admin, p_name: name, p_options: opts });
          store.name = name;
          store.session = { code: r.code, token: r.token, name };
          location.hash = '#/play';
        });
      };
    },

    numField(key, label, value, min, max) {
      return `<div class="field" style="margin:0">
        <label for="f_${key}">${esc(label)}</label>
        <input id="f_${key}" class="num" type="number" inputmode="numeric" min="${min}" max="${max}" value="${esc(value)}" required>
      </div>`;
    },

    // ------------------------------------------------------- decks tab
    renderDecks(body) {
      body.innerHTML = `
        <div class="stack-lg">
          <div class="row spread"><h3>Your decks</h3><button class="btn small" id="newDeck">New deck</button></div>
          <ul class="decklist">
            ${this.data.decks.map((dk) => `
              <li><button data-deck="${dk.id}">
                <span class="em" aria-hidden="true">${esc(dk.emoji)}</span>
                <span class="grow"><strong>${esc(dk.name)}</strong><br>
                  <span class="muted small">${esc(dk.description || '')}</span></span>
                <span class="muted small">${dk.questions}</span>
              </button></li>`).join('')}
          </ul>
        </div>`;
      $('#newDeck').onclick = () => { this.deck = { id: null, name: '', description: '', emoji: '🃏' }; this.questions = []; this.render(); };
      body.querySelectorAll('[data-deck]').forEach((b) => {
        b.onclick = () => act(b, async () => {
          this.deck = this.data.decks.find((x) => x.id === b.dataset.deck);
          this.questions = await rpc('bluff_admin_deck_questions', { p_password: store.admin, p_deck: this.deck.id }, { retries: 2 });
          this.editingQ = null;
          this.render();
        });
      });
    },

    renderDeck(body) {
      const dk = this.deck;
      const q = this.editingQ;
      body.innerHTML = `
        <div class="stack-lg">
          <button class="linkish" id="back">Back to all decks</button>

          <form id="deckForm" class="panel stack">
            <h3>${dk.id ? 'Deck details' : 'New deck'}</h3>
            <div class="row" style="align-items:flex-end">
              <div class="field" style="width:90px;margin:0"><label for="dEmoji">Icon</label>
                <input id="dEmoji" type="text" maxlength="8" value="${esc(dk.emoji)}" style="text-align:center"></div>
              <div class="field grow" style="margin:0"><label for="dName">Name</label>
                <input id="dName" type="text" maxlength="40" value="${esc(dk.name)}" required></div>
            </div>
            <div class="field"><label for="dDesc">Description</label>
              <input id="dDesc" type="text" maxlength="140" value="${esc(dk.description)}" placeholder="What kind of questions are in here?"></div>
            <div class="row spread">
              <button class="btn" id="saveDeck">${dk.id ? 'Save deck' : 'Create deck'}</button>
              ${dk.id ? '<button type="button" class="btn danger small" id="delDeck">Delete deck</button>' : ''}
            </div>
          </form>

          ${dk.id ? `
          <form id="qForm" class="panel stack">
            <h3>${q ? 'Edit question' : 'Add a question'}</h3>
            <div class="field"><label for="qPrompt">Question</label>
              <textarea id="qPrompt" maxlength="300" required placeholder="e.g. What does the word &quot;flibbertigibbet&quot; mean?">${esc(q ? q.prompt : '')}</textarea></div>
            <div class="field"><label for="qAnswer">Real answer</label>
              <input id="qAnswer" type="text" maxlength="80" value="${esc(q ? q.answer || '' : '')}" placeholder="Leave empty for an opinion question"></div>
            <p class="hint">Keep real answers short so they blend in with the fakes. Leave the answer empty and players vote for their favourite answer instead. Write {player} to put a random player's name in the question.</p>
            <div class="row">
              <button class="btn" id="saveQ">${q ? 'Save question' : 'Add question'}</button>
              ${q ? '<button type="button" class="linkish" id="cancelQ">Cancel</button>' : ''}
            </div>
          </form>

          <details class="panel">
            <summary><strong>Add many at once</strong></summary>
            <form id="bulkForm" class="stack" style="margin-top:12px">
              <p class="hint">One question per line. Put the real answer after a | sign, or leave it off for opinion questions.</p>
              <textarea id="bulk" rows="6" placeholder="Koalas sleep up to ___ hours a day. | 22&#10;What would {player} do with a time machine?"></textarea>
              <button class="btn" id="bulkBtn">Add questions</button>
            </form>
          </details>

          <div class="stack">
            <h3>${this.questions.length} question${this.questions.length === 1 ? '' : 's'}</h3>
            <ul class="qlist">
              ${this.questions.map((x) => `
                <li>
                  <div class="q">${esc(x.prompt)}<br>
                    <span class="a ${x.answer ? '' : 'none'}">${x.answer ? esc(x.answer) : 'Opinion: no right answer'}</span></div>
                  <button class="btn ghost small" data-editq="${x.id}">Edit</button>
                  <button class="btn danger small" data-delq="${x.id}" aria-label="Delete question">Delete</button>
                </li>`).join('')}
            </ul>
          </div>` : ''}
        </div>`;

      $('#back').onclick = () => { this.deck = null; this.show(); };
      $('#deckForm').onsubmit = (ev) => {
        ev.preventDefault();
        act($('#saveDeck'), async () => {
          const id = await rpc('bluff_admin_save_deck', {
            p_password: store.admin, p_id: dk.id, p_name: $('#dName').value,
            p_description: $('#dDesc').value, p_emoji: $('#dEmoji').value,
          });
          await this.reloadDeck(id);
          toast(dk.id ? 'Deck saved' : 'Deck created. Now add some questions.');
        });
      };
      const del = $('#delDeck');
      if (del) del.onclick = () => {
        if (!confirm(`Delete "${dk.name}" and all ${this.questions.length} of its questions? This cannot be undone.`)) return;
        act(del, async () => {
          await rpc('bluff_admin_delete_deck', { p_password: store.admin, p_id: dk.id });
          this.deck = null; toast('Deck deleted'); this.show();
        });
      };
      if (!dk.id) return;

      $('#qForm').onsubmit = (ev) => {
        ev.preventDefault();
        act($('#saveQ'), async () => {
          await rpc('bluff_admin_save_question', {
            p_password: store.admin, p_id: q ? q.id : null, p_deck: dk.id,
            p_prompt: $('#qPrompt').value, p_answer: $('#qAnswer').value,
          });
          this.editingQ = null;
          await this.reloadDeck(dk.id);
          toast(q ? 'Question saved' : 'Question added');
          const p = $('#qPrompt'); if (p) p.focus();
        });
      };
      const cancel = $('#cancelQ');
      if (cancel) cancel.onclick = () => { this.editingQ = null; this.render(); };

      $('#bulkForm').onsubmit = (ev) => {
        ev.preventDefault();
        const items = $('#bulk').value.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
          const i = l.lastIndexOf('|');
          return i === -1 ? { prompt: l, answer: '' } : { prompt: l.slice(0, i).trim(), answer: l.slice(i + 1).trim() };
        });
        if (!items.length) return toast('Paste at least one question.', true);
        act($('#bulkBtn'), async () => {
          const n = await rpc('bluff_admin_bulk_add', { p_password: store.admin, p_deck: dk.id, p_items: items });
          await this.reloadDeck(dk.id);
          toast(`Added ${n} question${n === 1 ? '' : 's'}`);
        });
      };

      body.querySelectorAll('[data-editq]').forEach((b) => {
        b.onclick = () => {
          this.editingQ = this.questions.find((x) => x.id === b.dataset.editq);
          this.render();
          $('#qPrompt').focus();
          $('#qForm').scrollIntoView({ behavior: 'smooth', block: 'center' });
        };
      });
      body.querySelectorAll('[data-delq]').forEach((b) => {
        b.onclick = () => {
          if (!confirm('Delete this question?')) return;
          act(b, async () => {
            await rpc('bluff_admin_delete_question', { p_password: store.admin, p_id: b.dataset.delq });
            await this.reloadDeck(dk.id);
          });
        };
      });
    },

    async reloadDeck(id) {
      const [overview, questions] = await Promise.all([
        rpc('bluff_admin_overview', { p_password: store.admin }, { retries: 2 }),
        rpc('bluff_admin_deck_questions', { p_password: store.admin, p_deck: id }, { retries: 2 }),
      ]);
      this.data = overview;
      this.deck = overview.decks.find((x) => x.id === id) || null;
      this.questions = questions;
      this.render();
    },

    // ---------------------------------------------------- settings tab
    renderSettings(body) {
      const d = this.data.defaults;
      body.innerHTML = `
        <div class="stack-lg">
          <form id="defaults" class="panel stack">
            <h3>Defaults for new games</h3>
            <div class="grid-2">
              ${this.numField('rounds', 'Rounds', d.rounds, 1, 30)}
              ${this.numField('write_secs', 'Writing time (s)', d.write_secs, 15, 300)}
              ${this.numField('vote_secs', 'Voting time (s)', d.vote_secs, 10, 180)}
              ${this.numField('reveal_secs', 'Results time (s)', d.reveal_secs, 5, 60)}
              ${this.numField('pts_truth', 'Points for finding the truth', d.pts_truth, 0, 10)}
              ${this.numField('pts_fool', 'Points per friend fooled', d.pts_fool, 0, 10)}
            </div>
            <div><button class="btn" id="saveDefaults">Save defaults</button></div>
          </form>

          <form id="pwForm" class="panel stack">
            <h3>Change admin password</h3>
            <div class="field"><label for="pw1">New password</label>
              <input id="pw1" type="password" autocomplete="new-password" minlength="6" required></div>
            <div class="field"><label for="pw2">Repeat new password</label>
              <input id="pw2" type="password" autocomplete="new-password" minlength="6" required></div>
            <div><button class="btn" id="savePw">Change password</button></div>
          </form>
        </div>`;

      $('#defaults').onsubmit = (ev) => {
        ev.preventDefault();
        const vals = {};
        ['rounds', 'write_secs', 'vote_secs', 'reveal_secs', 'pts_truth', 'pts_fool']
          .forEach((k) => { vals[k] = Number($(`#f_${k}`).value); });
        act($('#saveDefaults'), async () => {
          this.data.defaults = await rpc('bluff_admin_save_defaults', { p_password: store.admin, p_defaults: vals });
          toast('Defaults saved');
        });
      };
      $('#pwForm').onsubmit = (ev) => {
        ev.preventDefault();
        const a = $('#pw1').value; const b = $('#pw2').value;
        if (a !== b) return toast('The two passwords do not match.', true);
        act($('#savePw'), async () => {
          await rpc('bluff_admin_change_password', { p_password: store.admin, p_new: a });
          store.admin = a;
          $('#pw1').value = ''; $('#pw2').value = '';
          toast('Password changed');
        });
      };
    },
  };

  // =============================================================== GAME

  let G = null; // the running game session (null when not on the game screen)

  const Game = {
    start() {
      const ses = store.session;
      if (!ses) { location.hash = '#/'; return; }
      $app.className = 'app';
      $app.innerHTML = `<p class="waiting" style="margin-top:40px">Connecting to game ${esc(ses.code)}…</p>`;
      G = {
        ses, state: null, screenKey: '', alive: true,
        inflight: false, again: false,
        lastOk: Date.now(), offset: 0, samples: [],
        rt: false, channel: null, pollT: null, tickT: null, lastExpiry: 0,
        draft: { round: -1, text: '' }, editing: false, pendingVote: null,
      };
      this.subscribe();
      this.refresh();
      this.schedulePoll();
      G.tickT = setInterval(() => this.tick(), 200);
    },

    stop() {
      if (!G) return;
      G.alive = false;
      clearTimeout(G.pollT);
      clearInterval(G.tickT);
      if (G.channel) { try { sb.removeChannel(G.channel); } catch { /* ignore */ } }
      $net.hidden = true;
      G = null;
    },

    subscribe() {
      try {
        const g = G;
        g.channel = sb.channel(`bluff-${g.ses.code}`)
          .on('postgres_changes',
            { event: '*', schema: 'public', table: 'bluff_ticks', filter: `code=eq.${g.ses.code}` },
            () => { if (g.alive) this.refresh(); })
          .subscribe((status) => { g.rt = status === 'SUBSCRIBED'; });
      } catch { G.rt = false; }
    },

    schedulePoll() {
      if (!G || !G.alive) return;
      clearTimeout(G.pollT);
      const g = G;
      g.pollT = setTimeout(async () => {
        await this.refresh();
        if (g.alive) this.schedulePoll();
      }, g.rt ? 3500 : 2000);
    },

    serverNow() { return Date.now() + (G ? G.offset : 0); },

    async refresh() {
      const g = G;
      if (!g || !g.alive) return;
      if (g.inflight) { g.again = true; return; }
      g.inflight = true;
      const t0 = Date.now();
      try {
        const st = await rpc('bluff_get_state', { p_code: g.ses.code, p_token: g.ses.token });
        const t1 = Date.now();
        // Clock sync: trust the sample with the shortest round trip.
        g.samples.push({ rtt: t1 - t0, off: st.server_now - (t0 + t1) / 2 });
        if (g.samples.length > 12) g.samples.shift();
        g.offset = g.samples.reduce((a, b) => (b.rtt < a.rtt ? b : a)).off;
        g.lastOk = t1;
        if (g.alive) this.apply(st);
      } catch (e) {
        if (e.code === 'NOT_IN_GAME') {
          const wasFinished = g.state && g.state.game.status === 'finished';
          leaveToHome(wasFinished ? '' : e.message);
          return;
        }
        if (!g.state && e.code !== 'NET') {
          $app.innerHTML = `<div class="stack" style="margin-top:40px"><p class="error-text">${esc(e.message)}</p>
            <a class="btn" href="#/">Back</a></div>`;
        }
      } finally {
        g.inflight = false;
        if (g.again && g.alive) { g.again = false; this.refresh(); }
      }
    },

    tick() {
      const g = G;
      if (!g || !g.alive) return;
      $net.hidden = Date.now() - g.lastOk < 7000;
      const st = g.state;
      if (!st) return;
      const dl = st.game.deadline;
      if (dl) {
        const left = dl - this.serverNow();
        document.querySelectorAll('[data-total]').forEach((el) => {
          const total = Number(el.dataset.total) * 1000;
          const frac = Math.max(0, Math.min(1, left / total));
          el.firstElementChild.style.transform = `scaleX(${frac})`;
          el.classList.toggle('low', left < 6000);
        });
        document.querySelectorAll('[data-secs]').forEach((el) => {
          el.textContent = String(Math.max(0, Math.ceil(left / 1000)));
        });
        // Time's up locally: ask the server to move on (it double-checks the clock).
        if (left < -250 && Date.now() - g.lastExpiry > 1200) {
          g.lastExpiry = Date.now();
          this.refresh();
        }
      }
    },

    apply(st) {
      const g = G;
      g.state = st;
      if (st.me) {
        g.ses.name = st.me.name;
      }
      const key = `${st.game.status}:${st.game.round}`;
      if (key !== g.screenKey) {
        g.screenKey = key;
        g.editing = false;
        g.pendingVote = null;
        this.render(st);
        window.scrollTo({ top: 0 });
      } else {
        this.update(st);
      }
      this.tick();
    },

    // -------------------------------------------------------- pieces
    header(st) {
      const g = st.game;
      return `
        <header class="gbar">
          <button class="chip" id="codeChip" title="Share invite link">Code <b>${esc(g.code)}</b></button>
          ${g.round && g.status !== 'lobby' ? `<span class="chip" style="cursor:default">Round ${g.round} of ${g.total_rounds}</span>` : ''}
          <span class="chip" style="cursor:default"><span id="myScore">${st.me.score}</span>&nbsp;pts</span>
        </header>`;
    },

    timer(total) {
      return `
        <div class="timer" data-total="${total}" role="presentation"><i></i></div>
        <p class="muted small"><span class="secs" data-secs></span> seconds left</p>`;
    },

    playersHTML(st, mode) {
      const me = st.me;
      return st.players.map((p) => {
        const done = mode === 'answered' ? p.answered : mode === 'voted' ? p.voted : false;
        const away = !p.active;
        const kick = mode === 'lobby' && me.is_host && p.id !== me.id
          ? `<button class="x" data-kick="${p.id}" data-name="${esc(p.name)}" aria-label="Remove ${esc(p.name)}">×</button>` : '';
        return `<li class="player ${done ? 'done' : ''} ${away ? 'away' : ''}">
            <span class="dot" aria-hidden="true"></span>
            <span>${esc(p.name)}${p.id === me.id ? ' (you)' : ''}${p.is_host ? '<br><span class="tag">Host</span>' : ''}${away ? '<br><span class="tag" style="color:var(--lilac)">Away</span>' : ''}</span>
            ${done ? '<span class="check" aria-label="done">✓</span>' : kick}
          </li>`;
      }).join('');
    },

    hostbar(st) {
      if (!st.me.is_host) {
        return st.game.status === 'finished' ? '' : `<div class="hostbar"><button class="linkish" id="leave">Leave game</button></div>`;
      }
      const s = st.game.status;
      return `<div class="hostbar">
          ${s === 'writing' || s === 'voting' ? '<button class="btn ghost small" id="skip">Skip timer</button>' : ''}
          ${s === 'reveal' ? `<button class="btn small" id="skip">${st.game.round >= st.game.total_rounds ? 'Show final results' : 'Next round now'}</button>` : ''}
          ${s !== 'finished' && s !== 'lobby' ? '<button class="btn danger small" id="endGame">End game</button>' : ''}
          <a class="btn ghost small" href="#/admin">Host menu</a>
        </div>`;
    },

    // ------------------------------------------------------- screens
    render(st) {
      const s = st.game.status;
      if (s === 'lobby') $app.innerHTML = this.lobbyHTML(st);
      else if (s === 'writing') $app.innerHTML = this.writingHTML(st);
      else if (s === 'voting') $app.innerHTML = this.votingHTML(st);
      else if (s === 'reveal') $app.innerHTML = this.revealHTML(st);
      else $app.innerHTML = this.finishedHTML(st);
      this.bind(st);
      this.update(st);
    },

    // Updates the parts of the current screen that change within a phase,
    // without touching anything the player is typing.
    update(st) {
      const s = st.game.status;
      const score = $('#myScore'); if (score) score.textContent = st.me.score;
      const list = $('#players');
      if (list) {
        list.innerHTML = this.playersHTML(st, s === 'writing' ? 'answered' : s === 'voting' ? 'voted' : 'lobby');
        list.querySelectorAll('[data-kick]').forEach((b) => {
          b.onclick = () => {
            if (!confirm(`Remove ${b.dataset.name} from the game?`)) return;
            act(b, async () => { await this.call('bluff_host_kick', { p_player: b.dataset.kick }); });
          };
        });
      }
      const count = $('#pcount'); if (count) count.textContent = `${st.players.length} of 10`;
      const start = $('#start'); if (start) start.disabled = st.players.length < 2;

      if (s === 'writing') {
        const done = !!st.my_answer && !G.editing;
        $('#ansForm').hidden = done;
        $('#ansDone').hidden = !done;
        if (done) $('#ansText').textContent = st.my_answer;
        const left = st.players.filter((p) => p.active && !p.answered).length;
        const w = $('#waitNote');
        if (w) w.textContent = done ? (left ? `Waiting for ${left} more player${left === 1 ? '' : 's'}…` : 'Everyone is in!') : '';
      }
      if (s === 'voting') {
        const picked = G.pendingVote || st.my_vote;
        document.querySelectorAll('.card[data-id]').forEach((c) => c.classList.toggle('picked', c.dataset.id === picked));
        const left = st.players.filter((p) => p.active && !p.voted).length;
        const w = $('#waitNote');
        if (w) w.textContent = picked ? (left ? `Vote locked in. Waiting for ${left} more…` : 'Everyone has voted!') : '';
      }
    },

    lobbyHTML(st) {
      const host = st.players.find((p) => p.is_host);
      const where = `${location.host}${location.pathname}`.replace(/index\.html$/, '');
      return `${this.header(st)}
        <section class="stack-lg">
          <div class="center stack">
            <p class="muted">Friends join at <strong>${esc(where)}</strong> with this code</p>
            <div class="bigcode">${esc(st.game.code)}</div>
            <button class="btn ghost" id="invite">Share invite link</button>
          </div>
          <div class="stack">
            <div class="row spread"><h3>Players</h3><span class="muted small" id="pcount"></span></div>
            <ul class="players" id="players"></ul>
          </div>
          ${st.me.is_host ? `
            <div class="stack">
              <button class="btn block" id="start">Start game</button>
              <p class="muted small center">${st.game.total_rounds} rounds. You need at least 2 players; up to 10 can join.</p>
            </div>`
          : `<p class="waiting">Waiting for ${esc(host ? host.name : 'the host')} to start the game</p>`}
          ${this.hostbar(st)}
        </section>`;
    },

    writingHTML(st) {
      const truth = st.game.mode === 'truth';
      if (G.draft.round !== st.game.round) G.draft = { round: st.game.round, text: '' };
      return `${this.header(st)}
        <section class="stack-lg">
          <div class="stack">
            <h2 class="prompt">${esc(st.game.prompt)}</h2>
            ${this.timer(st.game.write_secs)}
          </div>
          <form id="ansForm" class="stack" autocomplete="off">
            <label for="ans">${truth ? 'Your fake answer' : 'Your answer'}</label>
            <input id="ans" type="text" maxlength="80" enterkeyhint="send" value="${esc(G.draft.text)}"
                   placeholder="${truth ? 'Something people will believe' : 'Make them laugh'}">
            <p class="hint">${truth
              ? `Fool your friends: you get ${st.game.pts_fool} point${st.game.pts_fool === 1 ? '' : 's'} for everyone who picks your answer.`
              : `There's no right answer. You get ${st.game.pts_fool} point${st.game.pts_fool === 1 ? '' : 's'} per vote.`}</p>
            <button class="btn block" id="ansBtn">Lock it in</button>
          </form>
          <div id="ansDone" class="panel stack" hidden>
            <p>Your answer: <strong id="ansText"></strong></p>
            <p class="waiting" id="waitNote"></p>
            <button class="linkish" id="ansEdit" style="align-self:flex-start">Change my answer</button>
          </div>
          <div class="stack"><h3>Who's done</h3><ul class="players" id="players"></ul></div>
          ${this.hostbar(st)}
        </section>`;
    },

    votingHTML(st) {
      const truth = st.game.mode === 'truth';
      return `${this.header(st)}
        <section class="stack-lg">
          <div class="stack">
            <h2 class="prompt">${esc(st.game.prompt)}</h2>
            ${this.timer(st.game.vote_secs)}
          </div>
          <p><strong>${truth ? 'Which one is the real answer?' : 'Vote for your favourite answer.'}</strong></p>
          <div class="cards" id="cards">
            ${st.options.map((o, i) => `
              <button class="card ${o.mine ? 'mine' : ''}" data-id="${o.id}" data-mine="${o.mine}"
                      data-suit="${SUITS[i % 4]}" style="--tilt:${TILTS[i % TILTS.length]}deg"
                      ${o.mine ? 'aria-disabled="true"' : ''}>
                ${esc(o.text)}${o.mine ? '<span class="own">Your answer</span>' : ''}
              </button>`).join('')}
          </div>
          <p class="waiting" id="waitNote"></p>
          <div class="stack"><h3>Who's voted</h3><ul class="players" id="players"></ul></div>
          ${this.hostbar(st)}
        </section>`;
    },

    revealHTML(st) {
      const truth = st.game.mode === 'truth';
      const last = st.game.round >= st.game.total_rounds;
      const names = (a) => a.join(', ');
      const ranked = [...st.players].sort((a, b) => b.score - a.score);
      return `${this.header(st)}
        <section class="stack-lg">
          <h2 class="prompt">${esc(st.game.prompt)}</h2>
          <div class="cards reveal">
            ${st.reveal.length ? st.reveal.map((r, i) => {
              let meta = '';
              let stamp = '';
              if (r.is_truth) {
                meta = 'The real answer';
                stamp = r.voters.length ? `Found by ${names(r.voters)}` : 'Nobody found it';
              } else {
                meta = r.authors.length ? `Written by ${names(r.authors)}` : '';
                if (r.voters.length) stamp = truth ? `Fooled ${names(r.voters)}` : `Votes from ${names(r.voters)}`;
              }
              return `<div class="card ${r.is_truth ? 'truth' : ''}" data-suit="${r.is_truth ? '★' : SUITS[i % 4]}"
                           style="--tilt:${TILTS[i % TILTS.length]}deg; --i:${i}">
                  ${esc(r.text)}
                  ${meta ? `<span class="meta">${esc(meta)}</span>` : ''}
                  ${stamp ? `<span class="stamp">${esc(stamp)}</span>` : ''}
                </div>`;
            }).join('') : '<p class="muted">Nobody answered this round.</p>'}
          </div>
          <div class="stack">
            <div class="row spread"><h3>Scores</h3>
              <span class="muted small">${last ? 'Final results' : 'Next round'} in <span class="secs" data-secs></span>s</span></div>
            <ol class="board">
              ${ranked.map((p) => `<li class="${p.id === st.me.id ? 'me' : ''}">
                  <span>${esc(p.name)}</span>
                  ${p.round_points ? `<span class="gain">+${p.round_points}</span>` : ''}
                  <span class="pts">${p.score}</span></li>`).join('')}
            </ol>
          </div>
          ${this.hostbar(st)}
        </section>`;
    },

    finishedHTML(st) {
      const ranked = [...st.players].sort((a, b) => b.score - a.score);
      const top = ranked.length ? ranked[0].score : 0;
      const winners = ranked.filter((p) => p.score === top);
      const meWon = winners.some((p) => p.id === st.me.id);
      return `${this.header(st)}
        <section class="stack-lg">
          <div class="winner">
            <div class="crown" aria-hidden="true">🏆</div>
            <h2>${esc(winners.map((p) => p.name).join(' & ') || 'Nobody')}</h2>
            <p class="muted">${winners.length > 1 ? 'share the win' : 'wins'} with ${top} point${top === 1 ? '' : 's'}${meWon ? '. Nicely done.' : ''}</p>
          </div>
          <ol class="board">
            ${ranked.map((p) => `<li class="${p.id === st.me.id ? 'me' : ''}"><span>${esc(p.name)}</span><span class="pts">${p.score}</span></li>`).join('')}
          </ol>
          <div class="stack">
            ${st.me.is_host ? '<button class="btn block" id="again">Play again with everyone</button>' : '<p class="waiting">The host can start another game with everyone here.</p>'}
            <button class="btn ghost block" id="exit">Leave</button>
          </div>
          ${st.me.is_host ? this.hostbar(st) : ''}
        </section>`;
    },

    // ------------------------------------------------------- actions
    async call(fn, extra = {}, retries = 2) {
      const g = G;
      const r = await rpc(fn, { p_code: g.ses.code, p_token: g.ses.token, ...extra }, { retries });
      if (g.alive) this.refresh();
      return r;
    },

    bind(st) {
      const chip = $('#codeChip'); if (chip) chip.onclick = () => shareInvite(st.game.code);
      const invite = $('#invite'); if (invite) invite.onclick = () => shareInvite(st.game.code);

      const start = $('#start');
      if (start) start.onclick = () => act(start, () => this.call('bluff_host_start'));

      const skip = $('#skip');
      if (skip) skip.onclick = () => act(skip, () => this.call('bluff_host_skip'));

      const end = $('#endGame');
      if (end) end.onclick = () => { if (confirm('End the game for everyone now?')) act(end, () => this.call('bluff_host_end')); };

      const leave = $('#leave');
      if (leave) leave.onclick = () => {
        if (!confirm('Leave this game? Your score will be lost.')) return;
        act(leave, async () => { await rpc('bluff_leave', { p_code: G.ses.code, p_token: G.ses.token }); leaveToHome(); });
      };

      const again = $('#again');
      if (again) again.onclick = () => act(again, () => this.call('bluff_host_restart'));
      const exit = $('#exit');
      if (exit) exit.onclick = () => leaveToHome();

      // writing
      const form = $('#ansForm');
      if (form) {
        const input = $('#ans');
        input.oninput = () => { G.draft.text = input.value; };
        if (!st.my_answer) setTimeout(() => input.focus({ preventScroll: true }), 50);
        form.onsubmit = (ev) => {
          ev.preventDefault();
          const text = input.value.trim();
          if (!text) { toast('Write an answer first.', true); return; }
          act($('#ansBtn'), async () => {
            await this.call('bluff_submit_answer', { p_text: text });
            G.editing = false;
            if (G.state) { G.state.my_answer = text; this.update(G.state); }
          });
        };
        $('#ansEdit').onclick = () => {
          G.editing = true;
          input.value = G.state.my_answer || G.draft.text;
          this.update(G.state);
          input.focus();
        };
      }

      // voting
      document.querySelectorAll('.card[data-id]').forEach((c) => {
        c.onclick = () => {
          if (c.dataset.mine === 'true') { toast('That one is yours. Pick another answer.'); return; }
          const prev = G.pendingVote;
          G.pendingVote = c.dataset.id;
          this.update(G.state);
          rpc('bluff_vote', { p_code: G.ses.code, p_token: G.ses.token, p_answer_id: c.dataset.id }, { retries: 2 })
            .then(() => { if (G) this.refresh(); })
            .catch((e) => {
              if (!G) return;
              G.pendingVote = prev;
              this.update(G.state);
              if (e.code === 'NOT_IN_GAME') leaveToHome(e.message); else toast(e.message, true);
            });
        };
      });
    },
  };

  // --------------------------------------------------------------- boot

  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && G) { Game.refresh(); Game.schedulePoll(); }
  });
  window.addEventListener('online', () => { if (G) Game.refresh(); });
  window.addEventListener('hashchange', route);

  // A saved game sends you straight back in (e.g. after a phone refresh).
  if (!location.hash && store.session) location.hash = '#/play';
  else route();
})();
