/* BATTLE ROYALE — affichage seulement. Toutes les règles sont dans la base (16_battle_royale.sql) :
   l'écran lit battle_state() et appelle battle_place / battle_unplace / battle_remove_royal / battle_chat_post / _list / _delete. */
(function () {
  var replyTo = null, menuId = null, S = null, HOST = null, picking = null, pane = 'duels', DEMO = null, demoView = 'place_adverse';
  var LOCAL = location.hostname === 'localhost' || location.hostname === '127.0.0.1';
  var ERR = { placements_fermes: 'Les placements sont fermés.', pas_capitaine: 'Réservé au capitaine.', rp_non_eligible: 'Ce RP ne peut pas participer.',
    deja_place: 'Ce RP est déjà placé.', duel_indisponible: 'Ce duel n’est plus disponible.', duel_complet: 'Ce duel a déjà 4 attaquants.',
    index_hors_marge: 'Index trop élevé pour ce duel.', pas_de_butin: 'Le butin est réservé aux meilleurs Premium vainqueurs.', butin_deja_pris: 'Tu as déjà pris ta Land.', butin_expire: 'Le délai de 24 h est passé.', land_deja_prise: 'Cette Land vient d’être prise.', insufficient_rpc: 'Pas assez de RPC.', team_deja_dans_ce_duel: 'Ta team est déjà dans ce duel.', quota_atteint: 'Ta team a rempli toutes ses places.',
    liste_figee: 'La liste est figée.', reserve_capitaines: 'Chat réservé aux capitaines adverses.', chat_ferme: 'Le chat est fermé.', message_invalide: 'Message vide ou trop long.' };

  // FR/EN : mêmes traductions que les duels (duels-i18n.js), clé = texte français.
  function T(x, v) { return window.dzT ? window.dzT(x, v) : x.replace(/\{(\w+)\}/g, function (_, k) { return v && v[k] != null ? v[k] : ''; }); }
  function LOC() { return typeof SPEEDIX_LANG !== 'undefined' && SPEEDIX_LANG === 'en' ? 'en-GB' : 'fr-FR'; }
  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
  function n(v) { return Math.round(+v || 0).toLocaleString(LOC()); }
  function pts(v) { var x = String(+v || 0); return LOC() === 'fr-FR' ? x.replace('.', ',') : x; }
  function day(d) { return new Date(d).toLocaleDateString(LOC(), { weekday: 'long', day: 'numeric', month: 'long', timeZone: 'Europe/Paris' }); }
  function left(to) {
    var m = Math.max(0, Math.round((new Date(to) - new Date(DEMO ? S.now : Date.now())) / 60000)), j = Math.floor(m / 1440), h = Math.floor(m % 1440 / 60);
    return j ? j + ' ' + T('j') + ' ' + h + ' h' : h + ' h ' + (m % 60) + ' min';
  }
  function toast(t) { if (typeof showToast === 'function') showToast(t); else alert(t); }

  async function load() {
    if (LOCAL && DEMO === null) { try { var f = await fetch('duels/battle-demo.json', { cache: 'no-store' }); DEMO = f.ok ? await f.json() : false; } catch (e) { DEMO = false; } }
    if (DEMO) {
      if (demoView === 'avant') { S = Object.assign({}, DEMO.place_adverse); delete S.battle; delete S.duels; delete S.squad; }
      else S = DEMO[demoView];
      return S;
    }
    var r = await supabaseClient.rpc('battle_state');
    S = r && r.data && r.data.enabled ? r.data : null;
    return S;
  }

  /* En aperçu local, on imite la réponse de la base sur les données d'essai (rien n'est envoyé). */
  function demoAct(fn, a) {
    if (fn === 'battle_claim_land') { var u = S.butin; u.me.taken = a.p_idx; u.lands.forEach(function (l) { if (l.idx === a.p_idx) l.free = false; }); (u.winners || []).forEach(function (w) { if (w.rank === u.me.rank) w.taken = a.p_idx; }); return { ok: true }; }
    if (fn === 'battle_place') {
      var d = S.duels.find(function (x) { return x.royal_id === a.p_royal; }), me = S.squad.find(function (x) { return x.id === a.p_attacker; });
      if (S.used >= S.quota) return { ok: false, error: 'quota_atteint' };
      d.attackers.push({ id: me.id, name: me.name, idx: me.idx, team_id: S.team_id, team: 'Ma team' }); me.placed = true; S.used++;
    } else if (fn === 'battle_unplace') {
      S.duels.forEach(function (x) { x.attackers = x.attackers.filter(function (y) { return y.id !== a.p_attacker; }); });
      var s = S.squad.find(function (x) { return x.id === a.p_attacker; }); if (s) s.placed = false; S.used--;
    } else if (fn === 'battle_remove_royal') { S.duels.find(function (x) { return x.royal_id === a.p_player; }).removed = a.p_removed; }
    
    return { ok: true };
  }
  async function act(fn, args) {
    var res;
    if (DEMO) res = demoAct(fn, args);
    else { var r = await supabaseClient.rpc(fn, args); res = r.error ? { ok: false, error: r.error.message } : r.data; await load(); }
    if (!res || !res.ok) toast(T(ERR[res && res.error] || (res && res.error) || 'Action impossible'));
    draw();
  }

  /* ---------- mêmes blocs que les duels (dz-card, dz-vs, dz-bar, dz-sc, dz-members) ---------- */
  function logo(t, small) {
    var cls = small ? ' class="br-mini"' : '';
    try { if (typeof getBlasonIdx === 'function' && typeof AVAIL_BLASON_SMALL !== 'undefined') { var i = getBlasonIdx(t); if (i >= 0 && AVAIL_BLASON_SMALL[i]) return '<img' + cls + ' src="' + esc(AVAIL_BLASON_SMALL[i]) + '" alt="">'; } } catch (e) {}
    return '<u' + cls + ' style="display:inline-block;background:' + esc((t && t.color) || '#334') + '"></u>';
  }
  function crown() { return '<u style="display:inline-flex;align-items:center;justify-content:center;background:#000;border-color:#e454ff;font-size:19px">⚔️</u>'; }
  function bar(a, b) {
    var tot = a + b, w = function (v) { return tot ? 100 * v / tot : 50; }, col = function (x, y) { return !tot ? '#555a6b' : x >= y ? '#2fe08a' : '#ff4d9d'; };
    return '<div class="dz-barwrap"><div class="dz-bar"><i style="width:' + w(a) + '%;background:' + col(a, b) + '"></i><i style="width:' + w(b) + '%;background:' + col(b, a) + '"></i></div></div>';
  }
  var ATT = '#e454ff';
  function teamBar(a, b, colorA) {
    var tot = a + b, w = function (v) { return tot ? 100 * v / tot : 50; };
    return '<div class="dz-barwrap"><div class="dz-bar br-teambar"><i style="width:' + w(a) + '%;background:' + colorA + '"></i><i style="width:' + w(b) + '%;background:' + ATT + '"></i></div></div>';
  }
  // Comme au golf : une seule pastille par duel, le solde, du côté qui mène (+1, ou +1,25 quand la victoire est écrasante).
  function won(mine, other) { var d = (+mine || 0) - (+other || 0); return d > 0 ? '<b class="br-plus">+' + pts(d) + '</b>' : ''; }
  function who(x) { return '<span' + (x.premium ? ' style="color:#f5c842"' : '') + '>' + esc(x.name) + (x.premium ? '<i class="br-star">★</i>' : '') + '</span>'; }
  function started() { return S.battle.status === 'live' || S.battle.status === 'done'; }

  function topCard() {
    var b = S.battle;
    if (!b) return '<div class="dz-card mine br-center"><div class="br-phase">' + T('La team à battre sera connue le 16') + '</div><div class="br-when">' + T('Battle le week-end du 22 au 24 janvier') + '</div><div class="dz-muted">' + T('La course au sommet est ouverte.') + '</div></div>';
    var phase = { announced: [T('EN PRÉPARATION'), T('Liste royale figée dans'), b.lock_at], locked: [T('PLACEMENTS'), T('Coup d’envoi dans'), b.start_at], live: [T('EN COURS'), T('Fin dans'), b.end_at], done: [T('TERMINÉ')] }[b.status];
    var r = 0, a = 0; (S.duels || []).forEach(function (d) { r += +d.pr || 0; a += +d.pa || 0; });
    if (b.result) { r = b.result.royal; a = b.result.attack; }
    var rc = esc((b.royal && b.royal.color) || '#f5c842');
    var end = '';
    if (b.result) end = '<div class="br-end">' + (b.result.winner === 'royal' ? '🏆 <b>' + esc(b.royal_name) + '</b>' + T(' garde la couronne : Légende du mois.') + ''
      : '🏆 <b>' + T('L’attaque l’emporte.') + '</b> ' + esc(b.royal_name) + T(' perd ') + (b.result.lands || []).length + ' Lands.') +
      '<br><span class="dz-yel">' + n(b.result.nyx_total) + '' + T(' NYX distribués') + '</span></div>';
    return '<div class="dz-card mine"><div class="dz-row" style="justify-content:space-between"><span class="dz-tag ' + (b.status === 'done' ? 'done' : 'fight') + '">' + phase[0] + '</span><span class="dz-muted">' + (phase[1] ? '⏳ ' + phase[1] + ' ' + left(phase[2]) : day(b.start_at)) + '</span></div>' +
      '<div class="dz-vs" style="margin-top:8px">' + logo(b.royal) + '<div class="mid"><span class="l" style="color:' + rc + '">👑 ' + esc(b.royal_name) + '</span><span class="x">⚔️</span><span class="r" style="color:#e454ff">' + T('Attaque') + '</span></div>' + crown() + '</div>' +
      (started() ? teamBar(r, a, rc) + '<div class="dz-sc br-total"><span style="color:' + rc + '">' + pts(r) + '</span><span class="dz-muted" style="align-self:center">duels</span><span style="color:' + ATT + '">' + pts(a) + '</span></div>' : '') + end + '</div>';
  }

  function duelCard(d) {
    var b = S.battle, live = started(), placing = b.status === 'locked', royalCap = S.is_captain && S.team_id === b.royal_team, atk = S.quota != null;
    var mineHere = d.attackers.some(function (x) { return x.team_id === S.team_id; }), isRoyalSide = S.team_id === b.royal_team, ours = mineHere || isRoyalSide;
    var cls = '';
    if (ours && !d.removed) cls = ' mine' + (live && (d.pts || d.att_pts) ? ((isRoyalSide ? d.pr > d.pa : d.pa > d.pr) ? ' win' : ' lose') : '');
    var h = '<div class="dz-card' + cls + (d.removed ? ' br-off' : '') + '">';
    if (live) h += bar(+d.pts || 0, +d.att_pts || 0) + '<div class="dz-sc br-duelsc"><span>' + n(d.pts) + won(d.pr, d.pa) + '</span><span>' + won(d.pa, d.pr) + n(d.att_pts) + '</span></div>';
    var left = '<div class="br-royal">' + logo(b.royal) + '<div class="dz-mrow">' + who(d) + '</div><div class="dz-muted">index ' + (d.idx == null ? '—' : d.idx) + '</div>' +
      (royalCap && b.status === 'announced' ? '<button class="dz-btn br-act ' + (d.removed ? 'green' : 'br-red') + '" data-br="remove" data-id="' + d.royal_id + '" data-v="' + (d.removed ? '0' : '1') + '">' + (d.removed ? T('Remettre') : T('Sortir')) + '</button>' : '') + '</div>';
    var rows = d.attackers.map(function (x) {
      var mine = x.team_id === S.team_id;
      return '<div class="br-line' + (mine ? ' me' : '') + '">' + logo(x, true) + '<div class="br-n">' + who(x) + '<small>' + esc(x.team) + '</small></div><b>' + (live ? n(x.pts) : x.idx) + '</b>' +
        (atk && placing && mine ? '<button class="dz-kick" data-br="unplace" data-id="' + x.id + '" title="' + T('Retirer du duel') + '">✕</button>' : '') + '</div>';
    });
    for (var i = rows.length; i < 4; i++) {
      var openAll = new Date(S.now) >= new Date(b.open_all_at), can = atk && placing && d.idx != null && !d.removed && (openAll || (!mineHere && S.used < S.quota));
      rows.push(can ? '<button class="br-line br-free" data-br="pick" data-id="' + d.royal_id + '">' + T('＋ Placer un RP') + '</button>' : '<div class="br-line br-empty">' + (live ? '' : T('Place libre')) + '</div>');
    }
    var k = d.attackers.length, malus = k > 0 && k < 4 && b.status !== 'announced' ? [50, 30, 15][k - 1] : 0;
    if (malus) rows.push('<div class="br-malus">' + T('Attaque −{n} % (places vides)', { n: malus }) + '</div>');
    h += '<div class="dz-members br-members">' + '<div>' + left + '</div><div>' + rows.join('') + '</div></div>';
    if (picking === d.royal_id && atk) {
      var ok = S.squad.filter(function (x) { return !x.placed && x.idx <= d.idx; }).sort(function (x, y) { return y.idx - x.idx; });
      h += '<div class="br-picker"><div class="dz-muted">' + T('Index autorisé : {n} ou moins', { n: d.idx }) + '</div>' +
        (ok.length ? ok.map(function (x) { return '<button class="dz-btn green" data-br="place" data-royal="' + d.royal_id + '" data-id="' + x.id + '">' + esc(x.name) + ' · ' + x.idx + (x.active ? '' : T(' · inactif')) + '</button>'; }).join('')
          : '<div class="dz-muted">' + T('Aucun RP de ta team dans cette marge.') + '</div>') + '</div>';
    }
    return h + '</div>';
  }

  function butinCard() {
    var u = S.butin; if (!u) return '';
    var open = new Date(S.now) < new Date(u.until), me = u.me, can = open && me && !me.taken;
    var lands = u.lands.map(function (l) {
      var by = (u.winners || []).filter(function (w) { return w.taken === l.idx; })[0];
      return '<div class="br-line"><div class="br-n"><span>' + T('Land n°{n}', { n: l.idx }) + (l.name ? ' · ' + esc(l.name) : '') + '</span></div>' +
        (by ? '<b>' + esc(by.name) + '</b>' : can && l.free ? '<button class="dz-btn green br-act" data-br="claim" data-idx="' + l.idx + '">' + T('Louer · ') + '' + n(u.cost) + ' RPC</button>' : '<b class="dz-muted">' + (l.free ? T('réservée') : T('libre')) + '</b>') + '</div>';
    }).join('');
    return '<div class="dz-card"><h3>' + T('🎁 Butin de guerre') + '</h3><div class="dz-muted">' + (open ? T('Réservé aux Premium vainqueurs · encore ') + left(u.until) : T('Terminé : les Lands non prises sont revenues dans le jeu.')) + '</div>' + lands +
      '<div class="dz-muted" style="margin-top:6px">' + (u.winners || []).map(function (w) { return w.rank + '. ' + esc(w.name); }).join(' · ') + '</div></div>';
  }

  function paneDuelsB() {
    var b = S.battle; if (!b || !S.duels) return topCard();
    var note = '';
    if (S.quota != null && b.status === 'locked') note = '<div class="br-banner">' + T('Tes places : ') + '<b>' + S.used + ' / ' + S.quota + '</b><br><span class="dz-muted">' +
      (new Date(S.now) >= new Date(b.open_all_at) ? T('Places ouvertes à tous, sans limite.') : T('Une seule par duel · ouvertes à tous le ') + day(b.open_all_at)) + '</span></div>';
    if (S.is_captain && S.team_id === b.royal_team && b.status === 'announced') note = '<div class="br-banner">' + T('Sors les RP qui ne jouent plus avant la clôture. Personne ne peut être ajouté.') + '</div>';
    var list = S.duels.filter(function (d) { return !d.removed || (S.is_captain && S.team_id === b.royal_team); });
    var grp = function (d) { return d.attackers.some(function (x) { return x.team_id === S.team_id; }) ? 0 : 1; };
    if (S.quota != null && b.status !== 'locked') list = list.slice().sort(function (x, y) { return grp(x) - grp(y); });
    return topCard() + butinCard() + note + list.map(duelCard).join('');
  }

  function paneRace() {
    var rows = (S.race || []).slice(0, 10).map(function (t, i) {
      return '<tr class="' + (t.team_id === S.team_id ? 'me' : '') + '"><td>' + (i + 1) + '</td><td class="t" style="color:' + esc(t.color || '#fff') + '">' + esc(t.name) + '</td><td>' + t.s_power + '</td><td>' + t.s_level + '</td><td>' + t.s_quiz + '</td><td>' + t.s_points + '</td><td class="s">' + Math.round(t.score) + '</td></tr>';
    }).join('');
    return '<div class="dz-card"><h3>' + T('🏔️ La course au sommet') + '</h3><table class="br-tab"><tr><th></th><th class="t">Team</th><th>' + T('Terr.') + '</th><th>Index</th><th>Quiz</th><th>Points</th><th>' + T('Indice') + '</th></tr>' + rows + '</table><div class="dz-muted" style="margin-top:8px">' + T('Territoire 40 % · index de la team, quiz et points 20 % chacun. Chaque note est sur 100.') + '</div></div>';
  }

  /* ---------- chat : même structure que les chats Team et Général (bulles, répondre, supprimer, sondage 3 s) ---------- */
  function lobbyRoom() { return !S.battle || S.battle.status === 'done'; }
  function room() { return lobbyRoom() ? null : S.battle.id; }
  function admin() { return typeof isAdmin === 'function' && isAdmin(); }
  function msgById(id) { return (S.chat || []).find(function (c) { return String(c.id) === String(id); }); }

  function msgHtml(c) {
    var me = !!c.mine, d = c.at ? new Date(c.at) : null;
    var when = d ? d.toLocaleDateString(LOC(), { day: '2-digit', month: '2-digit' }) + ' ' + d.toLocaleTimeString(LOC(), { hour: '2-digit', minute: '2-digit' }) : '';
    var av = c.avatar ? '<img class="br-av" src="' + esc(c.avatar) + '" alt="">' : '<div class="br-av">' + esc(String(c.name || '?').charAt(0).toUpperCase()) + '</div>';
    var quote = c.reply ? '<div class="br-quote" data-br="goto" data-id="' + esc(c.reply.id) + '"><b>' + esc(c.reply.name) + '</b><span>' + esc(c.reply.body) + '</span></div>' : '';
    var menu = '<div class="br-menu"' + (menuId === String(c.id) ? '' : ' hidden') + '><div data-br="reply" data-id="' + esc(c.id) + '">↩ ' + T('Répondre') + '</div>' +
      (me || admin() ? '<div class="del" data-br="del" data-id="' + esc(c.id) + '">🗑 ' + T('Supprimer') + '</div>' : '') + '</div>';
    return '<div class="br-msg' + (me ? ' me' : '') + '" id="br-m-' + esc(c.id) + '">' + av + '<div class="br-bubble"><div class="br-meta"><b>' + esc(c.name) + '</b><small>' + when + '</small>' +
      '<span class="br-opt" data-br="menu" data-id="' + esc(c.id) + '">⌄' + menu + '</span></div>' + (c.team ? '<div class="br-team">' + esc(c.team) + '</div>' : '') + quote +
      '<div class="br-text">' + esc(c.body) + '</div></div></div>';
  }
  function msgsHtml() {
    return (S.chat || []).length ? S.chat.map(msgHtml).join('') : '<div class="br-empty">' + T('Aucun message.') + '</div>';
  }
  function paneChat() {
    var lobby = lobbyRoom(), open = lobby || !started(), r = replyTo && msgById(replyTo);
    return '<div class="br-chatbox"><div class="br-chat" id="br-chat">' + msgsHtml() + '</div>' +
      (open ? '<div class="br-reply"' + (r ? '' : ' hidden') + '><div><b>↩ ' + T('Réponse à') + ' ' + esc(r ? r.name : '') + '</b><span>' + esc(r ? r.body : '') + '</span></div><i data-br="noreply">✕</i></div>' +
        '<div class="br-send"><input id="br-msg" type="text" maxlength="' + (admin() ? 500 : 300) + '" placeholder="' + T('Ton message') + '"><button data-br="send">→</button></div>' : '') +
      '</div><div class="dz-muted br-note">' + (lobby ? T('Entre capitaines. Dès qu’une team à battre est désignée, elle n’a plus accès au chat.') : T('La team à battre ne voit pas ce chat.')) + '</div>';
  }

  /* Seuls les messages sont redessinés : la saisie en cours et la position de lecture restent. */
  function drawMsgs(toBottom) {
    var el = HOST && HOST.querySelector('#br-chat'); if (!el) return;
    var bottom = toBottom || el.scrollTop + el.clientHeight >= el.scrollHeight - 40, y = el.scrollTop;
    el.innerHTML = msgsHtml();
    el.scrollTop = bottom ? el.scrollHeight : y;
  }
  async function refreshChat(toBottom) {
    if (!DEMO) {
      var r = await supabaseClient.rpc('battle_chat_list', { p_battle: room() });
      if (!r || r.error || !r.data || !r.data.ok) return;
      if (!toBottom && JSON.stringify(r.data.chat) === JSON.stringify(S.chat)) return;
      S.chat = r.data.chat;
    }
    drawMsgs(toBottom);
  }
  async function sendMsg() {
    var i = HOST.querySelector('#br-msg'), body = i && i.value.trim(); if (!body) return;
    var r = replyTo && msgById(replyTo), res = { ok: true };
    i.value = '';
    if (DEMO) S.chat.push({ id: Date.now(), mine: true, name: 'Moi', team: 'Ma team', body: body, at: new Date().toISOString(), reply: r ? { id: r.id, name: r.name, body: r.body } : null });
    else { var q = await supabaseClient.rpc('battle_chat_post', { p_battle: room(), p_body: body, p_reply: r ? r.id : null }); res = q.error ? { ok: false, error: q.error.message } : q.data; }
    if (!res || !res.ok) { i.value = body; toast(T(ERR[res && res.error] || (res && res.error) || 'Action impossible')); return; }
    setReply(null);
    refreshChat(true);
  }
  async function delMsg(id) {
    if (DEMO) S.chat = S.chat.filter(function (c) { return String(c.id) !== id; });
    else { var q = await supabaseClient.rpc('battle_chat_delete', { p_id: +id }); if (q.error || !q.data || !q.data.ok) toast(T('Action impossible')); }
    if (String(replyTo) === id) setReply(null);
    refreshChat();
  }
  function setReply(id) {
    replyTo = id;
    var box = HOST.querySelector('.br-reply'), r = id && msgById(id); if (!box) return;
    box.hidden = !r;
    box.querySelector('b').textContent = '↩ ' + T('Réponse à') + ' ' + (r ? r.name : '');
    box.querySelector('span').textContent = r ? r.body : '';
    if (r) HOST.querySelector('#br-msg').focus();
  }
  function goTo(id) {
    var m = HOST.querySelector('#br-m-' + id); if (!m) return;
    m.scrollIntoView({ behavior: 'smooth', block: 'center' });
    m.classList.add('flash'); setTimeout(function () { m.classList.remove('flash'); }, 900);
  }
  /* Sondage 3 s, seulement quand le chat est à l'écran. */
  setInterval(function () { if (!document.hidden && pane === 'chat' && S && S.chat && !DEMO && HOST && HOST.offsetParent && HOST.querySelector('#br-chat')) refreshChat(); }, 3000);

  function paneRulesB() {
    var R = [
      ['👑 La team à battre', ['Désignée le 16, avec les chiffres du 1er au 15.', 'Territoire 40 % · index de la team 20 % · quiz 20 % · points au classement 20 %.', 'Toute la team est engagée, sauf les RP à l’infirmerie.']],
      ['👥 Les attaquants', ['Les capitaines adverses placent leurs RP, 4 par duel, en dessous une pénalité est appliquée.', '1 place pour 2 RP actifs.', 'Une seule place par team dans un même duel.', 'Index des attaquants : inférieur ou égal à celui du RP royal.']],
      ['⏱️ Déroulé', ['72 h pour gagner les duels.']],
      ['🏆 Points', ['Score d’un RP royal contre la moyenne de ses attaquants.', 'Places vides : la moyenne de l’attaque perd 15 % (1 place), 30 % (2 places), 50 % (3 places).', 'Duel gagné : 1 pt.', 'Égalité parfaite : la défense gagne.', 'Bonus de +0,25 pt si écart de points supérieur à 40 %.']],
      ['💰 Récompense', ['La team royale gagne : titre de Légende du mois et 96 NYX par RP qui a couru.', 'L’attaque gagne : 96 NYX par duel gagné, à partager entre les RP, et la team royale perd 6 Lands.', 'Égalité : la team royale gagne le titre et les NYX.', 'Bonus : 5 points d’écart ou plus, 120 NYX au lieu de 96.', 'Butin de guerre : les 6 meilleurs Premium vainqueurs ont 24 h pour louer l’une des 6 Lands perdues.']],
      ['🚫 Absents', ['Un RP inscrit en attaque qui ne court pas manque la Battle suivante.']]
    ];
    return R.map(function (r) { return '<div class="rules-section"><h3>' + T(r[0]) + '</h3><ul class="dz-rules">' + r[1].map(function (x) { return '<li>' + T(x) + '</li>'; }).join('') + '</ul></div>'; }).join('');
  }

  function tile(k, emoji, label) {
    var cls = k === 'rules' ? 'glass-gold' : pane === k ? 'solid-green' : 'white';
    return '<button class="tour-tile-btn ' + cls + '" data-br="pane" data-v="' + k + '"><span class="tour-tile-border"></span><span class="tour-tile-fill"></span><span class="tour-tile-emoji">' + emoji + '</span>' + T(label) + '</button>';
  }

  function demoBar() {
    if (!DEMO) return '';
    var v = [['avant', 'Avant'], ['place_royal', 'Capit. royal'], ['place_adverse', 'Capit. adverse'], ['direct', 'En direct'], ['fini', 'Terminé']];
    return '<div class="br-demo"><span>ESSAI LOCAL</span>' + v.map(function (x) { return '<button class="' + (demoView === x[0] ? 'on' : '') + '" data-br="view" data-v="' + x[0] + '">' + x[1] + '</button>'; }).join('') + '</div>';
  }

  function draw() {
    if (!HOST) return;
    if (!S) { HOST.innerHTML = '<div class="dz-list"><div class="dz-card dz-muted">' + T('Pas de Battle pour le moment.') + '</div></div>'; return; }
    var sc = HOST.closest('.dz-body'), y = sc ? sc.scrollTop : 0;
    var old = HOST.querySelector('#br-msg'), draft = old ? old.value : '', list = HOST.querySelector('#br-chat'), ly = list ? list.scrollTop : null;
    if (pane === 'chat' && !S.chat) pane = 'duels';
    var tiles = tile('duels', '⚔️', 'Duels') + tile('race', '🏔️', 'Classement') + (S.chat ? tile('chat', '💬', 'Chat') : '') + tile('rules', '📜', 'Règles');
    var body = pane === 'race' ? paneRace() : pane === 'chat' ? paneChat() : pane === 'rules' ? paneRulesB() : paneDuelsB();
    HOST.innerHTML = '<div class="dz-tabs br-tabs">' + tiles + '</div><div class="dz-list' + (pane === 'rules' ? ' dz-rules-page' : '') + '">' + body + '</div>' + demoBar();
    if (sc) sc.scrollTop = y;
    var input = HOST.querySelector('#br-msg'), box = HOST.querySelector('#br-chat');
    if (input) input.value = draft;
    if (box) box.scrollTop = ly === null ? box.scrollHeight : ly;
  }

  function onClick(e) {
    var b = e.target.closest('[data-br]');
    if (menuId && (!b || b.dataset.br !== 'menu')) { menuId = null; HOST.querySelectorAll('.br-menu').forEach(function (m) { m.hidden = true; }); }
    if (!b) return;
    e.stopPropagation();   // les boutons Battle ne passent pas par les actions des duels
    var k = b.dataset.br;
    if (k === 'pane') { pane = b.dataset.v; picking = null; draw(); var sc = HOST.closest('.dz-body'); if (sc) sc.scrollTop = 0; }
    else if (k === 'view') { demoView = b.dataset.v; picking = null; pane = 'duels'; load().then(draw); }
    else if (k === 'pick') { picking = picking === b.dataset.id ? null : b.dataset.id; draw(); }
    else if (k === 'place') { picking = null; act('battle_place', { p_battle: S.battle.id, p_royal: b.dataset.royal, p_attacker: b.dataset.id }); }
    else if (k === 'claim') act('battle_claim_land', { p_battle: S.battle.id, p_idx: +b.dataset.idx });
    else if (k === 'unplace') act('battle_unplace', { p_battle: S.battle.id, p_attacker: b.dataset.id });
    else if (k === 'remove') act('battle_remove_royal', { p_battle: S.battle.id, p_player: b.dataset.id, p_removed: b.dataset.v === '1' });
    else if (k === 'send') sendMsg();
    else if (k === 'menu') { menuId = menuId === b.dataset.id ? null : b.dataset.id; drawMsgs(); }
    else if (k === 'reply') setReply(b.dataset.id);
    else if (k === 'noreply') setReply(null);
    else if (k === 'del') delMsg(b.dataset.id);
    else if (k === 'goto') goTo(b.dataset.id);
  }

  window.Battle = {
    load: load,
    render: async function (el) { if (HOST !== el) { HOST = el; el.addEventListener('click', onClick); el.addEventListener('keydown', function (e) { if (e.key === 'Enter' && e.target.id === 'br-msg') sendMsg(); }); } await load(); draw(); }
  };
})();
