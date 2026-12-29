/* SPEEDIX — Carte des teams (onglet « Carte » de l'écran Duels) : carte FIXE (28/12/2026).
 * Chaque team a une place fixe sur un seul continent ; sa taille = son nombre de Lands (duel_map_data). Des cases vertes (à louer) bordent le continent
 * et forment quelques poches entre les territoires. Une team en duel a un contour rouge et une icône (⚔️, ou le nombre de duels) : on la touche
 * pour ouvrir le duel. AFFICHAGE uniquement : aucune règle n'est calculée ici. Appelé par duels-app.js. */
(function () {
  'use strict';
  var S = 24, SQ3 = Math.sqrt(3), D = SQ3 * S, NS = 'http://www.w3.org/2000/svg';
  var GROW = 5, MIN_CELLS = 7, SQUARE = 6, RED = '#ff2d46', GREEN = '#2fe08a', GOLD = '#ffd24a';
  var DIRS = [[1, 0], [1, -1], [0, -1], [-1, 0], [-1, 1], [0, 1]];
  // place de chaque team : [angle en degrés (0 = est, 90 = sud), distance au centre 0..1, couleur sur la carte]
  var PLACE = {
    wild: [62, .62, '#8a7d63'],   // terres sauvages : locations des RP sans team ou en Team Open
    'c6d16ec1-5fc3-4d31-9061-5196e1cb250c': [225, .55, '#2e8b57'], // Alligators
    'b2b5a8c0-52ff-4ec5-b614-d544f8b3ee23': [315, .55, '#e8871e'], // Toucans
    'ce19972a-bc82-49e7-a58c-448cbf7ec032': [150, .45, '#8e5bd9'], // Squirrels Crazy
    'f95a14fa-46b9-4a1f-a0f9-c6f69edaeaf9': [35, .50, '#c9a227'],  // Ibex
    '8e7cff8a-abc9-47ad-8953-7c9c500e44bc': [100, .65, '#2f6fe0'], // Cagous
    '9d123c6e-8618-44cc-903f-730fc87309a7': [185, .00, '#d9508a'], // Fenix
    'b6115afb-6192-4c32-83bf-c9f09b85c821': [80, .75, '#6b7a99'],  // Rhinos
    'da5e512b-6aa8-4258-bd4c-e6a23562bac1': [345, .80, '#17a2a2'], // Shooters
    'da1cba0e-724a-44f0-825d-9b957bd6de9e': [125, .95, '#7cae2a'], // Apaches
    '687bc32a-4b2f-4c15-bffb-0bde59aa9f09': [270, .92, '#a9a9b8'], // Goats
    '45182aab-1ccb-46c1-818d-ca350c16af6f': [195, .95, '#46c6ee'], // Wolf
    '27bc3ac8-e486-42d9-ae3d-c648e288f50f': [10, .95, '#4b4fc4'],  // Jokers
    'ffac6535-4921-494b-842d-e39161bc2451': [55, .97, '#c77dff'],  // Queens
    '1dcf713f-a349-4aaf-89bc-d87b62606dec': [165, .97, '#9a5b3a'], // Fighters
    'd57272db-559e-4a70-a164-de071322a858': [290, .95, '#6f42c1'], // Sorcerers
    '795bd19f-efe8-4c73-aecc-5782ae0f19ed': [355, .98, '#f2c14e'], // Shibainus
    '4272f03b-6726-41bc-b700-a9233c4915dc': [245, .97, '#c98b6b'], // Chihuahuas
    '72ade8ae-9dde-4cd2-922a-e3e318ba0c73': [100, .98, '#b08900']  // Lions
  };
  var POCKETS = [[268, .45], [20, .22], [130, .28], [200, .62], [60, .68], [330, .22], [232, .12], [112, .55]];
  var MD = { teams: [], mine: null }, ACTIVE = [], me = null, myT = null, selTeam = null, view = null, ctx = null, bound = false, L = null, lastKey = null, AR = 1, home = null, size = '';
  var $ = function (id) { return document.getElementById(id); };
  var esc = function (x) { return typeof escapeHtml === 'function' ? escapeHtml(String(x == null ? '' : x)) : String(x == null ? '' : x).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); };
  var fmt = function (n) { return Math.round(n || 0).toLocaleString('fr-FR'); };
  var teamName = function (id) { return ctx.team(id).name || '?'; };
  // team inconnue de PLACE (nouvelle team) : une place au bord tirée de son identifiant, toujours la même
  function place(id) {
    if (PLACE[id]) return PLACE[id];
    var h = 0; String(id).split('').forEach(function (ch) { h = (h * 31 + ch.charCodeAt(0)) % 3600; });
    return [h / 10, .97, 'hsl(' + (h % 360) + ',55%,52%)'];
  }
  var color = function (id) { return place(id)[2]; };
  var cart = function (q, r) { return [S * SQ3 * (q + r / 2), S * 1.5 * r]; };
  var key = function (q, r) { return q + ',' + r; };

  // répartit les cases entre les places avec des effectifs EXACTS en minimisant la somme des distances² (territoires d'un seul bloc)
  function assign(P, seeds, cap) {
    var K = seeds.length, lab = new Array(P.length), size = cap.map(function () { return 0; }), members = cap.map(function () { return []; });
    var cost = P.map(function (p) { return seeds.map(function (z) { var dx = p[0] - z[0], dy = p[1] - z[1]; return dx * dx + dy * dy; }); });
    var move = cap.map(function () { return []; });   // move[u][v] = case de u la moins chère à céder à v
    var offer = function (u, q) { for (var v = 0; v < K; v++) if (v !== u) { var d = cost[q][v] - cost[q][u]; if (!move[u][v] || d < move[u][v].d) move[u][v] = { d: d, q: q }; } };
    var redo = function (u) { move[u] = []; members[u].forEach(function (q) { offer(u, q); }); };
    for (var i = 0; i < P.length; i++) {
      var best = [], via = [], u, v;
      for (u = 0; u < K; u++) { best[u] = cost[i][u]; via[u] = -1; }
      for (var it = 0; it < K; it++) {     // plus court chemin jusqu'à une team qui a encore de la place
        var changed = false;
        for (u = 0; u < K; u++) for (v = 0; v < K; v++) { var e = move[u][v]; if (e && best[u] + e.d < best[v] - 1e-6) { best[v] = best[u] + e.d; via[v] = u; changed = true; } }
        if (!changed) break;
      }
      var end = -1; for (u = 0; u < K; u++) if (size[u] < cap[u] && (end < 0 || best[u] < best[end])) end = u;
      var path = [end], seen = {}; seen[end] = 1; while (via[path[0]] >= 0 && !seen[via[path[0]]]) { seen[via[path[0]]] = 1; path.unshift(via[path[0]]); }
      size[end]++;
      for (var k = path.length - 1; k > 0; k--) { var from = path[k - 1], to = path[k], c = move[from][to].q; members[from].splice(members[from].indexOf(c), 1); members[to].push(c); lab[c] = to; }
      members[path[0]].push(i); lab[i] = path[0];
      if (path.length > 1) path.forEach(redo); else offer(path[0], i);
    }
    return lab;
  }

  // disposition : ne dépend QUE des nombres de Lands (jamais des duels), pour que la carte ne bouge pas quand un duel commence
  function build() {
    var T = (MD.teams || []).filter(function (t) { return +t.n > 0; }).map(function (t) { return { id: t.id, n: +t.n, own: +t.own, won: +t.won || 0, grown: +t.grown || 0, etapes: +t.etapes || 0 }; }).concat(+MD.wild > 0 ? [{ id: 'wild', n: +MD.wild, own: 0, won: 0, grown: 0, etapes: 0 }] : []).sort(function (a, b) { return a.id < b.id ? -1 : 1; });
    var fr = $('dz-map'); if (fr && fr.clientWidth && fr.clientHeight) AR = Math.round(Math.max(.75, Math.min(2.2, fr.clientWidth / fr.clientHeight)) * 10) / 10;   // le continent prend la forme du cadre
    var k = AR + JSON.stringify(T); if (k === lastKey && L) return; lastKey = k; view = null;
    L = { teams: T, cells: {}, owner: {}, green: [], c: {} };
    if (!T.length) return;
    var cap = T.map(function (t) { return Math.max(t.n, MIN_CELLS); }).concat(POCKETS.map(function () { return 3; })), N = cap.reduce(function (a, b) { return a + b; }, 0);
    var norm = function (x, y) { return Math.pow(Math.pow(Math.abs(x), SQUARE) + Math.pow(Math.abs(y), SQUARE), 1 / SQUARE); }, dist = function (p) { return norm(p[0] / Math.sqrt(AR), p[1] * Math.sqrt(AR)); }, all = [], M = Math.ceil(Math.sqrt(N)) + 6, q, r;
    for (q = -M * 2; q <= M * 2; q++) for (r = -M; r <= M; r++) { var p = cart(q, r); all.push({ q: q, r: r, p: p, d: dist(p) }); }
    all.sort(function (a, b) { return (a.d - b.d) || (a.q - b.q) || (a.r - b.r); });
    var disc = all.slice(0, N), RAD = disc[N - 1].d, inDisc = {};
    disc.forEach(function (x) { inDisc[key(x.q, x.r)] = 1; });
    var at = function (a, f) { a *= Math.PI / 180; var k = RAD * f / norm(Math.cos(a), Math.sin(a)); return [k * Math.cos(a) * Math.sqrt(AR), k * Math.sin(a) / Math.sqrt(AR)]; };
    var seeds = T.map(function (t) { var z = place(t.id); return at(z[0], z[1]); }).concat(POCKETS.map(function (z) { return at(z[0], z[1]); }));
    var lab = assign(disc.map(function (x) { return x.p; }), seeds, cap);
    disc.forEach(function (x, i) {
      if (lab[i] >= T.length) return;   // poche : vide, sauf les cases « + » choisies plus bas
      var id = T[lab[i]].id; (L.cells[id] = L.cells[id] || []).push(x); L.owner[key(x.q, x.r)] = id;
    });
    T.forEach(function (t) {
      var cs = L.cells[t.id] || [], cx = cs.reduce(function (a, x) { return a + x.p[0]; }, 0) / cs.length, cy = cs.reduce(function (a, x) { return a + x.p[1]; }, 0) / cs.length;
      cs.sort(function (a, b) { return Math.hypot(a.p[0] - cx, a.p[1] - cy) - Math.hypot(b.p[0] - cx, b.p[1] - cy); });   // propriétés au cœur, locations autour
      L.c[t.id] = [cx, cy];
    });
    // nature de chaque case, du cœur vers le bord : villes étapes, Lands d'équipe (t.won), propriétés, locations
    L.kind = {};
    T.forEach(function (t) {
      var c = L.c[t.id], free = (t.n > 20 ? 40 : 30) + S * .6, under = function (x) { return Math.hypot(x.p[0] - c[0], x.p[1] - c[1]) < free; };
      var all = L.cells[t.id] || [], vis = all.filter(function (x) { return !under(x); }), hid = all.filter(under), o = all[0];
      // anneau après anneau autour du cœur, et dans le sens des aiguilles d'une montre : les cases d'une même nature se touchent
      var ring = function (x) { var a = x.q - o.q, b = x.r - o.r; return (Math.abs(a) + Math.abs(b) + Math.abs(a + b)) / 2; }, turn = function (x) { return (Math.atan2(x.p[1] - o.p[1], x.p[0] - o.p[0]) + Math.PI * 2 - Math.PI * .8) % (Math.PI * 2); };   // départ en bas à gauche : ni sous le nom ni sous l'icône de duel
      vis.sort(function (a, b) { return (ring(a) - ring(b)) || (turn(a) - turn(b)); });
      var put = function (list, n, kind) { list.splice(0, Math.max(0, n)).forEach(function (x) { L.kind[key(x.q, x.r)] = kind; }); };
      put(vis, t.etapes, 'etape'); put(vis, t.won, 'team');
      var own = t.own - t.etapes, hidden = Math.min(own, hid.length);   // sous le blason : des propriétés
      put(hid, hidden, 'own'); put(vis, own - hidden, 'own');
    });
    // cases à louer : seulement quelques-unes par team, collées à sa frontière (pourtour ou poche)
    var free = {};
    disc.forEach(function (x, i) {
      if (lab[i] >= T.length) free[key(x.q, x.r)] = { q: x.q, r: x.r, p: x.p };
      DIRS.forEach(function (v) { var q2 = x.q + v[0], r2 = x.r + v[1]; if (!inDisc[key(q2, r2)]) free[key(q2, r2)] = { q: q2, r: r2, p: cart(q2, r2) }; });
    });
    var taken = {};
    T.forEach(function (t) {
      if (t.id === 'wild') return;
      var cand = Object.keys(free).filter(function (k2) { var x = free[k2]; return !taken[k2] && DIRS.some(function (v) { return L.owner[key(x.q + v[0], x.r + v[1])] === t.id; }); }).map(function (k2) { return free[k2]; });
      if (!cand.length) return;
      var far = cand.reduce(function (a, x) { return dist(x.p) > dist(a.p) ? x : a; });   // côté extérieur de la carte, groupées
      var near = function (x) { return Math.hypot(x.p[0] - far.p[0], x.p[1] - far.p[1]); };
      cand.sort(function (a, b) { return near(a) - near(b); }).slice(0, Math.max(0, GROW - t.grown)).forEach(function (x) { taken[key(x.q, x.r)] = 1; L.green.push({ p: x.p, team: t.id }); });
    });
  }

  var hexPts = function (p, s) { var o = ''; for (var k = 0; k < 6; k++) { var a = Math.PI / 180 * (60 * k - 30); o += (p[0] + s * Math.cos(a)).toFixed(1) + ',' + (p[1] + s * Math.sin(a)).toFixed(1) + ' '; } return o; };
  function el(parent, n, a, txt) { var e = document.createElementNS(NS, n); for (var k in a) e.setAttribute(k, a[k]); if (txt != null) e.textContent = txt; parent.appendChild(e); return e; }
  // côté k d'une case (vers la voisine DIRS à l'angle 60k), à la distance s du centre
  function side(p, k, s) { var am = Math.PI / 3 * k, a1 = am - Math.PI / 6, a2 = am + Math.PI / 6; return 'M' + (p[0] + s * Math.cos(a1)).toFixed(1) + ' ' + (p[1] + s * Math.sin(a1)).toFixed(1) + 'L' + (p[0] + s * Math.cos(a2)).toFixed(1) + ' ' + (p[1] + s * Math.sin(a2)).toFixed(1); }
  var SIDE_DIR = [[1, 0], [0, 1], [-1, 1], [-1, 0], [0, -1], [1, -1]];   // voisine située à l'angle 60k
  function bounds(points, pad, svg) {
    var x0 = 1e9, x1 = -1e9, y0 = 1e9, y1 = -1e9;
    points.forEach(function (p) { x0 = Math.min(x0, p[0]); x1 = Math.max(x1, p[0]); y0 = Math.min(y0, p[1]); y1 = Math.max(y1, p[1]); });
    x0 -= pad; x1 += pad; y0 -= pad; y1 += pad;
    var w = x1 - x0, h = y1 - y0, ar = Math.max(.5, (svg.clientWidth || 360) / Math.max(1, svg.clientHeight || 400));
    return ar > w / h ? [x0 - (h * ar - w) / 2, y0, h * ar, h] : [x0, y0 - (w / ar - h) / 2, w, w / ar];
  }
  function tap(node, fn) {   // un glissement de la carte n'ouvre rien ; « click » évite le clic fantôme au doigt
    var at = null; node.style.cursor = 'pointer';
    node.addEventListener('pointerdown', function (e) { at = [e.clientX, e.clientY]; });
    node.addEventListener('click', function (e) { if (at && Math.hypot(e.clientX - at[0], e.clientY - at[1]) < 8) fn(); at = null; });
  }

  // duel = null : carte générale ; duel = {attackerTeam, defenderTeam, att, def} : les 2 teams restent allumées, le reste s'éteint
  function render(svg, duel) {
    svg.innerHTML = '';
    if (!L || !L.teams.length) return;
    var defs = el(svg, 'defs', {}), g = el(svg, 'g', {}), prefix = svg.id + '-';
    var lit = function (id) { return duel ? (id === duel.attackerTeam || id === duel.defenderTeam) : (selTeam === null || selTeam === id); };
    var everything = L.green.map(function (x) { return x.p; }); Object.keys(L.cells).forEach(function (id) { L.cells[id].forEach(function (x) { everything.push(x.p); }); });
    var box;
    if (duel) {
      var two = (L.cells[duel.attackerTeam] || []).concat(L.cells[duel.defenderTeam] || []).map(function (x) { return x.p; });
      box = bounds(two.length ? two : everything, 90, svg);
    } else { home = bounds(everything, 16 + S, svg); if (!view) view = home; box = view; }
    svg.setAttribute('viewBox', box.join(' '));
    var u = box[2] / (svg.clientWidth || 360);   // unités de carte par pixel d'écran

    L.teams.forEach(function (t) {
      var col = color(t.id), grp = el(g, 'g', { opacity: lit(t.id) ? 1 : .16 });
      if (t.id === 'wild') grp.setAttribute('data-wild', '1');
      var pid = prefix + 'won-' + t.id;
      if (t.won) {   // motif hachuré à la couleur de la team
        var pat = el(defs, 'pattern', { id: pid, width: S / 2, height: S / 2, patternUnits: 'userSpaceOnUse', patternTransform: 'rotate(45)' });
        el(pat, 'rect', { width: S / 2, height: S / 2, fill: '#0b1020' }); el(pat, 'rect', { width: S / 4, height: S / 2, fill: col });
      }
      (L.cells[t.id] || []).forEach(function (x) {
        var k = L.kind[key(x.q, x.r)];
        if (k === 'team') el(grp, 'polygon', { points: hexPts(x.p, S - 5), fill: 'url(#' + pid + ')', stroke: '#fff', 'stroke-width': 5, 'stroke-linejoin': 'round' });
        else el(grp, 'polygon', { points: hexPts(x.p, S - 1.2), fill: col, 'fill-opacity': k ? 1 : .55 });
      });
    });
    L.green.forEach(function (x) {   // case « + » ; seule celle de ma team se touche (louer une Land)
      var p = x.p, op = duel ? .35 : (lit(x.team) ? 1 : .25), grp = el(g, 'g', { opacity: op });
      el(grp, 'polygon', { points: hexPts(p, S - 3), fill: GREEN, 'fill-opacity': .05, stroke: GREEN, 'stroke-opacity': .4, 'stroke-width': 2, 'stroke-dasharray': '8 5' });
      el(grp, 'path', { d: 'M' + (p[0] - 5.5) + ' ' + p[1] + 'h11M' + p[0] + ' ' + (p[1] - 5.5) + 'v11', stroke: GREEN, 'stroke-opacity': .55, 'stroke-width': 2.8, 'stroke-linecap': 'round' });
      if (!duel && ctx.canGrow && x.team === myT) tap(grp, ctx.onGrow);
    });
    var blinks = blinkCells(duel), blink = {}; blinks.forEach(function (b) { blink[key(b.cell.q, b.cell.r)] = 1; });
    var count = {}; ACTIVE.forEach(function (d) { count[d.attackerTeam] = (count[d.attackerTeam] || 0) + 1; count[d.defenderTeam] = (count[d.defenderTeam] || 0) + 1; });
    // frontières : blanches entre deux teams, noires ailleurs (ni blanc ni rouge autour d'une case qui clignote)
    Object.keys(L.cells).forEach(function (id) {
      var white = '', black = '';
      L.cells[id].forEach(function (x) { SIDE_DIR.forEach(function (v, k) { var o = L.owner[key(x.q + v[0], x.r + v[1])]; if (o === id) return; if (o) { if (!blink[key(x.q, x.r)] && !blink[key(x.q + v[0], x.r + v[1])]) white += side(x.p, k, S); } else black += side(x.p, k, S); }); });
      var op = lit(id) ? .9 : .2;
      el(g, 'path', { d: black, fill: 'none', stroke: '#000', 'stroke-width': 7, 'stroke-linecap': 'round', opacity: op });
      el(g, 'path', { d: white, fill: 'none', stroke: '#fff', 'stroke-width': 7, 'stroke-linecap': 'round', opacity: op });
    });
    Object.keys(L.cells).forEach(function (id) {   // villes étapes : contour or (liseré sombre pour rester lisible sur toute couleur)
      L.cells[id].forEach(function (x) {
        if (L.kind[key(x.q, x.r)] !== 'etape') return;
        var grp = el(g, 'g', { opacity: lit(id) ? 1 : .2 });
        el(grp, 'polygon', { points: hexPts(x.p, S - 4), fill: 'none', stroke: '#000', 'stroke-width': 11, 'stroke-linejoin': 'round', opacity: .6 });
        el(grp, 'polygon', { points: hexPts(x.p, S - 4), fill: 'none', stroke: GOLD, 'stroke-width': 6, 'stroke-linejoin': 'round' });
      });
    });
    if (!duel) Object.keys(L.cells).forEach(function (id) {   // contour rouge des teams en duel (rentré dans le territoire)
      if (!count[id]) return; var d = '';
      L.cells[id].forEach(function (x) { if (!blink[key(x.q, x.r)]) SIDE_DIR.forEach(function (v, k) { if (L.owner[key(x.q + v[0], x.r + v[1])] !== id) d += side(x.p, k, S - 4.5); }); });
      el(g, 'path', { d: d, fill: 'none', stroke: RED, 'stroke-width': 6, 'stroke-linecap': 'round', opacity: lit(id) ? 1 : .2 });
    });
    if (!duel) mineOutline(g, lit);
    blinks.forEach(function (b) { el(g, 'polygon', { points: hexPts(b.cell.p, S - 1), fill: b.col, stroke: b.col, 'stroke-width': 4, 'stroke-linejoin': 'round', 'class': 'dz-blink', opacity: lit(b.team) ? 1 : .15 }); });
    // blasons, noms et icônes de duel
    L.teams.forEach(function (t) {
      if (!L.cells[t.id]) return;
      var p = L.c[t.id], r = t.n > 20 ? 40 : 30, grp = el(g, 'g', { opacity: lit(t.id) ? 1 : .25 }), logo = ctx.logoUrl(t.id);
      el(grp, 'circle', { cx: p[0], cy: p[1], r: r + 3, fill: '#0b1020', stroke: '#fff', 'stroke-width': 4 });
      if (logo) {
        var cp = el(defs, 'clipPath', { id: prefix + t.id }); el(cp, 'circle', { cx: p[0], cy: p[1], r: r });
        el(grp, 'image', { href: logo, x: p[0] - r, y: p[1] - r, width: 2 * r, height: 2 * r, 'clip-path': 'url(#' + prefix + t.id + ')' });
      }
      if (t.id === 'wild') {   // terres sauvages : le blason des Team Open
        el(grp, 'circle', { cx: p[0], cy: p[1], r: r, fill: '#fff' });
        el(grp, 'image', { href: 'team-open-logo.webp', x: p[0] - r * .8, y: p[1] - r * .8, width: r * 1.6, height: r * 1.6 });
      }
      if (t.n > 20 || (duel && lit(t.id))) { var lbl = el(grp, 'text', { x: p[0], y: duel ? p[1] + r + 17 * u : nameY(t.id, p, r), 'text-anchor': 'middle', 'font-size': duel ? 14 * u : 31, 'font-weight': 700, 'font-family': 'Rajdhani,sans-serif', fill: '#fff', stroke: '#070a14', 'stroke-width': duel ? 4 * u : 9, 'paint-order': 'stroke' }, teamName(t.id).toUpperCase());
        if (t.id === 'wild') {   // nom sur 2 lignes
          var x = lbl.getAttribute('x'); lbl.textContent = '';
          teamName(t.id).toUpperCase().split(' ').forEach(function (w, k) { el(lbl, 'tspan', { x: x, dy: k ? '1em' : 0 }, w); });
        } }
      if (!duel && count[t.id]) {
        var off = (r + 5 + 24) / Math.SQRT2, b = [p[0] + off, p[1] - off];   // l'icône touche le blason sans le masquer
        el(grp, 'circle', { cx: b[0], cy: b[1], r: 24, fill: RED, stroke: '#fff', 'stroke-width': 4 });
        el(grp, 'text', { x: b[0], y: b[1] + 10, 'text-anchor': 'middle', 'font-size': 29, 'font-weight': 700, fill: '#fff' }, count[t.id] > 1 ? String(count[t.id]) : '⚔️');
        el(grp, 'circle', { cx: p[0], cy: p[1], r: r + 22, fill: '#000', 'fill-opacity': 0, 'data-duel-team': t.id });   // zone tactile : blason + icône
        tap(grp, function () { ctx.onDuel(t.id); });
      }
    });
    if (duel) duelOverlay(g, duel, u);
  }
  // le nom se place vers le bas du territoire, pour ne pas couvrir les Lands groupées autour du blason
  function nameY(id, p, r) { var low = Math.max.apply(null, L.cells[id].map(function (x) { return x.p[1]; })); return Math.max(p[1] + r + 34, p[1] + (low - p[1]) * .8); }
  // Lands mises en duel : une case qui clignote chez chacune des 2 teams, tournée vers l'adversaire (verte / rose pour ma team, jaune sinon)
  function blinkCells(duel) {
    var used = {}, out = [];
    ACTIVE.forEach(function (d) {
      if (duel && !(d.attackerTeam === duel.attackerTeam && d.defenderTeam === duel.defenderTeam)) return;
      var mine = d.attackerTeam === myT || d.defenderTeam === myT, col = !mine ? '#f5c842' : ((d.attackerTeam === myT) === (d.att > d.def) ? GREEN : '#ff1fa8');
      [[d.attackerTeam, d.defenderTeam], [d.defenderTeam, d.attackerTeam]].forEach(function (pair) {
        var target = L.c[pair[1]], cs = L.cells[pair[0]]; if (!cs || !target) return;
        var best = cs.filter(function (x) { var k = L.kind[key(x.q, x.r)]; return !used[key(x.q, x.r)] && k !== 'own' && k !== 'etape'; })   // jamais une propriété (pas de duel dessus)
          .sort(function (a, b) { return Math.hypot(a.p[0] - target[0], a.p[1] - target[1]) - Math.hypot(b.p[0] - target[0], b.p[1] - target[1]); })[0];
        if (!best) return; used[key(best.q, best.r)] = 1;
        out.push({ cell: best, col: col, team: pair[0] });
      });
    });
    return out;
  }
  // mes Lands (propriétés + locations) : un îlot entouré de blanc dans le territoire de ma team, visible par moi seul
  function mineOutline(g, lit) {
    var n = MD.mine ? (+MD.mine.own || 0) + (+MD.mine.loc || 0) : 0, cs = myT && L.cells[myT];
    if (!n || !cs || !lit(myT)) return;
    var t = L.teams.filter(function (x) { return x.id === myT; })[0], h = 0; String(me).split('').forEach(function (ch) { h = (h * 31 + ch.charCodeAt(0)) % 3600; });
    var c = L.c[myT], rb = cs[Math.max(0, Math.min(t.own, cs.length) - 1)].p, rad = Math.hypot(rb[0] - c[0], rb[1] - c[1]), a = h / 10 * Math.PI / 180, anchor = [c[0] + rad * Math.cos(a), c[1] + rad * Math.sin(a)];
    var mine = cs.slice().sort(function (x, y) { return Math.hypot(x.p[0] - anchor[0], x.p[1] - anchor[1]) - Math.hypot(y.p[0] - anchor[0], y.p[1] - anchor[1]); }).slice(0, n), set = {};
    mine.forEach(function (x) { set[key(x.q, x.r)] = 1; });
    var d = ''; mine.forEach(function (x) { SIDE_DIR.forEach(function (v, k) { if (!set[key(x.q + v[0], x.r + v[1])]) d += side(x.p, k, S - 1); }); });
    el(g, 'path', { d: d, fill: 'none', stroke: '#000', 'stroke-width': 9, 'stroke-linecap': 'round', opacity: .65 });
    el(g, 'path', { d: d, fill: 'none', stroke: '#fff', 'stroke-width': 4, 'stroke-linecap': 'round', 'stroke-dasharray': '10 8' });
  }
  function duelOverlay(g, duel, u) {
    var a = L.c[duel.attackerTeam], b = L.c[duel.defenderTeam]; if (!a || !b) return;
    var dx = b[0] - a[0], dy = b[1] - a[1], c = [(a[0] + b[0]) / 2 - dy * .14, (a[1] + b[1]) / 2 + dx * .14];
    var q = function (t) { return [(1 - t) * (1 - t) * a[0] + 2 * (1 - t) * t * c[0] + t * t * b[0], (1 - t) * (1 - t) * a[1] + 2 * (1 - t) * t * c[1] + t * t * b[1]]; };
    var from = .18, to = .80, pts = []; for (var j = 0; j <= 30; j++) pts.push(q(from + (to - from) * j / 30));
    var path = 'M' + pts.map(function (p) { return p[0].toFixed(1) + ' ' + p[1].toFixed(1); }).join('L');
    el(g, 'path', { d: path, fill: 'none', stroke: '#000', 'stroke-width': 7 * u, 'stroke-linecap': 'round', opacity: .7 });
    el(g, 'path', { d: path, fill: 'none', stroke: RED, 'stroke-width': 3.2 * u, 'stroke-dasharray': 8 * u + ' ' + 5 * u });
    var e = pts[30], f = pts[28], an = Math.atan2(e[1] - f[1], e[0] - f[0]), s = 10 * u;
    el(g, 'polygon', { points: [0, 2.4, -2.4].map(function (o) { return (e[0] + s * Math.cos(an + o)) + ',' + (e[1] + s * Math.sin(an + o)); }).join(' '), fill: RED, stroke: '#000', 'stroke-width': u });
    var m = q(.5);
    el(g, 'circle', { cx: m[0], cy: m[1], r: 17 * u, fill: '#0b1020', stroke: RED, 'stroke-width': 3 * u });
    el(g, 'text', { x: m[0], y: m[1] + 6 * u, 'text-anchor': 'middle', 'font-size': 18 * u }, '⚔️');
    [[duel.attackerTeam, duel.att], [duel.defenderTeam, duel.def]].forEach(function (x) {
      var p = L.c[x[0]], w = 74 * u, h = 28 * u, y = p[1] - 58 * u;
      el(g, 'rect', { x: p[0] - w / 2, y: y, width: w, height: h, rx: 8 * u, fill: '#0b1020', stroke: color(x[0]), 'stroke-width': 3 * u });
      el(g, 'text', { x: p[0], y: y + 20.5 * u, 'text-anchor': 'middle', 'font-size': 20 * u, 'font-weight': 700, 'font-family': 'Rajdhani,sans-serif', fill: '#fff' }, fmt(x[1]));
    });
  }

  function drawMap() {
    var svg = $('dz-map'); if (!svg) return;
    render(svg, null);
    var chip = $('dz-selchip');   // team choisie dans le Classement : se retire d'un clic sur ce bouton
    if (chip) {
      chip.innerHTML = selTeam ? '<button>' + (ctx.logoUrl(selTeam) ? '<img src="' + esc(ctx.logoUrl(selTeam)) + '" alt="">' : '<u></u>') + '<span>' + esc(teamName(selTeam)) + '</span><b>✕</b></button>' : '';
      var cb = chip.querySelector('button'); if (cb) cb.onclick = function () { selTeam = null; drawMap(); };
    }
  }
  function bindMap(svg) {
    var ptrs = {}, dr = null, pinch = null;
    var apply = function () {   // jamais plus loin que la vue d'ensemble ; on déplace librement sans pouvoir perdre la carte
      if (home) {
        var w = Math.min(view[2], home[2]), h = w * view[3] / view[2], cx = view[0] + view[2] / 2, cy = view[1] + view[3] / 2;
        view = [Math.max(home[0], Math.min(cx, home[0] + home[2])) - w / 2, Math.max(home[1], Math.min(cy, home[1] + home[3])) - h / 2, w, h];
      }
      svg.setAttribute('viewBox', view.join(' '));
    };
    // le cadre change de taille (rotation, fenêtre redimensionnée, mise en page tardive) : la carte est recalculée
    if (window.ResizeObserver) new ResizeObserver(function () {
      var k = svg.clientWidth + 'x' + svg.clientHeight;
      if (!svg.clientWidth || !svg.clientHeight || k === size) return;
      size = k; view = null; build(); drawMap();
    }).observe(svg);
    var zoomAt = function (f, cx, cy) {   // zoom autour d'un point de l'écran (f < 1 = on se rapproche)
      if (!view) return;
      var r = svg.getBoundingClientRect(), mx = view[0] + (cx - r.left) / r.width * view[2], my = view[1] + (cy - r.top) / r.height * view[3];
      view = [mx - (mx - view[0]) * f, my - (my - view[1]) * f, view[2] * f, view[3] * f]; apply();
    };
    var dist = function () { var k = Object.keys(ptrs); return Math.hypot(ptrs[k[0]][0] - ptrs[k[1]][0], ptrs[k[0]][1] - ptrs[k[1]][1]); };
    var mid = function () { var k = Object.keys(ptrs); return [(ptrs[k[0]][0] + ptrs[k[1]][0]) / 2, (ptrs[k[0]][1] + ptrs[k[1]][1]) / 2]; };
    svg.addEventListener('wheel', function (e) {
      e.preventDefault(); if (!view) return;
      if (e.ctrlKey || e.metaKey) { zoomAt(Math.exp(Math.max(-30, Math.min(30, e.deltaY)) * .008), e.clientX, e.clientY); return; }
      var r = svg.getBoundingClientRect(); view = [view[0] + e.deltaX / r.width * view[2], view[1] + e.deltaY / r.height * view[3], view[2], view[3]]; apply();
    }, { passive: false });
    svg.addEventListener('pointerdown', function (e) {
      if (!view) return;
      if (e.isPrimary) { ptrs = {}; pinch = null; }   // un doigt « resté collé » ne doit pas transformer le glissement en zoom
      ptrs[e.pointerId] = [e.clientX, e.clientY];
      if (Object.keys(ptrs).length === 2) { pinch = dist(); dr = null; } else dr = [e.clientX, e.clientY, view[0], view[1]];
    });
    var up = function (e) { delete ptrs[e.pointerId]; pinch = null; dr = null; var k = Object.keys(ptrs); if (k.length === 1) dr = [ptrs[k[0]][0], ptrs[k[0]][1], view[0], view[1]]; };
    addEventListener('pointerup', up); addEventListener('pointercancel', up);
    addEventListener('pointermove', function (e) {
      if (!ptrs[e.pointerId]) return; ptrs[e.pointerId] = [e.clientX, e.clientY];
      if (pinch && Object.keys(ptrs).length === 2) { var d = dist(), m = mid(); if (d > 4 && pinch > 4) zoomAt(pinch / d, m[0], m[1]); pinch = d; return; }
      if (!dr || !view) return; var r = svg.getBoundingClientRect(); view[0] = dr[2] - (e.clientX - dr[0]) / r.width * view[2]; view[1] = dr[3] - (e.clientY - dr[1]) / r.height * view[3]; apply();
    });
  }

  // données communes (carte générale et vue d'un duel) ; `c.duels` = duels en cours dont le temps n'est pas écoulé
  function load(c) {
    ctx = c; me = c.me; myT = c.myTeam; MD = c.mapData || { teams: [], mine: null };
    ACTIVE = (c.duels || []).map(function (d) { var x = d.loss || {}; return { id: d.id, attackerTeam: d.attacker_team, defenderTeam: d.defender_team, att: x.att || 0, def: x.def || 0 }; });
    build();
  }
  function draw(c) {
    load(c);
    var svg = $('dz-map'); if (!svg) return;
    if (!bound || bound !== svg) { bindMap(svg); bound = svg; }
    drawMap();
  }
  function drawFocus(c, svg, duelId) {
    load(c);
    var d = ACTIVE.filter(function (x) { return x.id === duelId; })[0];
    if (d && svg) render(svg, d);
  }
  window.DuelsMap = { draw: draw, drawFocus: drawFocus, color: color, reset: function () { view = null; selTeam = null; }, select: function (id) { selTeam = id || null; } };
})();
