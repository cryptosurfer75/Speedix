-- BATTLE ROYALE (règles validées le 29/12/2026). SOURCE UNIQUE : tout se décide ici, l'appli ne fait qu'afficher.
-- Calendrier relatif au début (start) : annonce = start-6 j, liste figée = start-5 j, places ouvertes à tous = start-2 j, fin = start+3 j.

CREATE TABLE IF NOT EXISTS battle_royale (
  id bigserial PRIMARY KEY, royal_team uuid NOT NULL, announce_at timestamptz NOT NULL, lock_at timestamptz NOT NULL,
  open_all_at timestamptz NOT NULL, start_at timestamptz NOT NULL UNIQUE, end_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'announced' CHECK (status IN ('announced','locked','live','done')),
  ranking jsonb, result jsonb, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE IF NOT EXISTS battle_royals (
  battle_id bigint REFERENCES battle_royale ON DELETE CASCADE, player_id uuid, idx integer, removed boolean NOT NULL DEFAULT false,
  PRIMARY KEY (battle_id, player_id));
CREATE TABLE IF NOT EXISTS battle_places (
  battle_id bigint REFERENCES battle_royale ON DELETE CASCADE, attacker_id uuid, royal_id uuid NOT NULL, team_id uuid NOT NULL,
  idx integer, placed_by uuid, placed_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (battle_id, attacker_id));
CREATE TABLE IF NOT EXISTS battle_chat (
  id bigserial PRIMARY KEY, battle_id bigint REFERENCES battle_royale ON DELETE CASCADE, author_id uuid NOT NULL, team_id uuid,
  body text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 500), created_at timestamptz NOT NULL DEFAULT now());
-- RP inscrit qui n'a pas couru : manque la Battle suivante.
CREATE TABLE IF NOT EXISTS battle_bans (player_id uuid, missed_battle bigint REFERENCES battle_royale ON DELETE CASCADE, PRIMARY KEY (player_id, missed_battle));
ALTER TABLE battle_chat ADD COLUMN IF NOT EXISTS reply_to_id bigint REFERENCES battle_chat ON DELETE SET NULL;
ALTER TABLE battle_royale ENABLE ROW LEVEL SECURITY;
ALTER TABLE battle_royals ENABLE ROW LEVEL SECURITY;
ALTER TABLE battle_places ENABLE ROW LEVEL SECURITY;
ALTER TABLE battle_chat ENABLE ROW LEVEL SECURITY;
ALTER TABLE battle_bans ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON battle_royale, battle_royals, battle_places, battle_chat, battle_bans FROM anon, authenticated;

-- Butin de guerre : les 6 meilleurs Premium vainqueurs en attaque ont 24 h pour louer chacun une des Lands libérées.
-- Pendant ce temps les Lands sont en statut 'butin' : aucune autre fonction ne les prend (elles exigent 'free'/'rented').
CREATE TABLE IF NOT EXISTS battle_butin (battle_id bigint REFERENCES battle_royale ON DELETE CASCADE, player_id uuid, rank integer NOT NULL,
  until_at timestamptz NOT NULL, taken_idx integer, PRIMARY KEY (battle_id, player_id));
ALTER TABLE battle_butin ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON battle_butin FROM anon, authenticated;

-- Horloge (réglable uniquement en SQL, pour les tests).
CREATE OR REPLACE FUNCTION public._battle_now() RETURNS timestamptz LANGUAGE sql STABLE AS
$$ SELECT coalesce(nullif(current_setting('battle.now', true), '')::timestamptz, now()) $$;

-- Indice de team : territoire 40 % (4 000 = 100), niveau 20 % (index 1 000), quiz 20 % (4 000), points 20 % (15 000).
CREATE OR REPLACE FUNCTION public._battle_ranking(p_from timestamptz, p_to timestamptz)
RETURNS TABLE (team_id uuid, name text, power integer, level integer, quiz integer, points integer,
               s_power integer, s_level integer, s_quiz integer, s_points integer, score numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  WITH t AS (SELECT id, name FROM teams WHERE parent_team_id IS NULL AND NOT _team_is_open(id)),
  m AS (SELECT _team_of(p.id) tid, p.id pid FROM players p WHERE p.deleted_at IS NULL AND p.deletion_requested_at IS NULL),
  pts AS (SELECT m.tid, m.pid, coalesce(sum(r.points), 0) v FROM m LEFT JOIN runs r
            ON r.player_id = m.pid AND r.run_date >= p_from AND r.run_date < p_to AND NOT coalesce(r.flagged, false) GROUP BY 1, 2),
  -- MIROIR de teamScoreFromPts / TEAM_COEF_BANDS (index.html) — garder synchro.
  pr AS (SELECT tid, round(sum(v * CASE WHEN rn <= 6 THEN 1 WHEN rn <= 13 THEN 0.6 ELSE 0.4 END) / 6.0)::integer v
           FROM (SELECT tid, v, row_number() OVER (PARTITION BY tid ORDER BY v DESC) rn FROM pts) z GROUP BY 1),
  qz AS (SELECT m.tid, m.pid, sum(w.rpc_delta) v FROM m JOIN wallet_tx w ON w.player_id = m.pid
           WHERE w.reason = 'Cash Run' AND w.rpc_delta > 0 AND w.created_at >= p_from AND w.created_at < p_to GROUP BY 1, 2),
  qr AS (SELECT tid, round(sum(v) FILTER (WHERE rn <= 6) / 6.0)::integer v
           FROM (SELECT tid, v, row_number() OVER (PARTITION BY tid ORDER BY v DESC) rn FROM qz) z GROUP BY 1),
  lv AS (SELECT m.tid, round(avg(i.idx))::integer v FROM m JOIN player_index i ON i.player_id = m.pid GROUP BY 1),
  r AS (SELECT t.id, t.name, _team_power(t.id) pw, coalesce(lv.v, 0) lv, coalesce(qr.v, 0) qz, coalesce(pr.v, 0) pt
          FROM t LEFT JOIN lv ON lv.tid = t.id LEFT JOIN qr ON qr.tid = t.id LEFT JOIN pr ON pr.tid = t.id),
  n AS (SELECT r.*, least(100, r.pw / 40.0) sp, least(100, r.lv / 10.0) sl, least(100, r.qz / 40.0) sq, least(100, r.pt / 150.0) spt FROM r)
  SELECT id, name, pw, lv, qz, pt, round(sp)::integer, round(sl)::integer, round(sq)::integer, round(spt)::integer,
         round(0.4 * sp + 0.2 * sl + 0.2 * sq + 0.2 * spt, 1)
    FROM n WHERE EXISTS (SELECT 1 FROM m WHERE m.tid = n.id) ORDER BY 11 DESC, 3 DESC
$$;

CREATE OR REPLACE FUNCTION public._battle_month_start(p timestamptz) RETURNS timestamptz LANGUAGE sql STABLE AS
$$ SELECT date_trunc('month', p AT TIME ZONE 'Europe/Paris') AT TIME ZONE 'Europe/Paris' $$;

-- Désigne la team à battre et engage TOUTE la team (hors infirmerie et privés de Battle).
CREATE OR REPLACE FUNCTION public.battle_announce(p_start timestamptz) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_at timestamptz := p_start - interval '6 days'; v_from timestamptz; v_team uuid; v_rank jsonb; v_id bigint; v_prev bigint;
BEGIN
  IF auth.uid() IS NOT NULL AND auth.uid() <> '0cba7ec2-3d9d-4b08-9b51-280aa0c05a28'::uuid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'forbidden'); END IF;
  IF EXISTS (SELECT 1 FROM battle_royale WHERE status <> 'done') THEN RETURN jsonb_build_object('ok', false, 'error', 'battle_en_cours'); END IF;
  v_from := _battle_month_start(v_at);
  SELECT jsonb_agg(to_jsonb(x) ORDER BY x.score DESC, x.power DESC) INTO v_rank FROM _battle_ranking(v_from, v_at) x;
  v_team := (v_rank -> 0 ->> 'team_id')::uuid;
  IF v_team IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'aucune_team'); END IF;
  SELECT max(id) INTO v_prev FROM battle_royale WHERE status = 'done';
  INSERT INTO battle_royale (royal_team, announce_at, lock_at, open_all_at, start_at, end_at, ranking)
  VALUES (v_team, v_at, p_start - interval '5 days', p_start - interval '2 days', p_start, p_start + interval '3 days', v_rank)
  RETURNING id INTO v_id;
  INSERT INTO battle_royals (battle_id, player_id, idx)
  SELECT v_id, p.id, i.idx FROM players p LEFT JOIN player_index i ON i.player_id = p.id
   WHERE _team_of(p.id) = v_team AND p.deleted_at IS NULL AND p.deletion_requested_at IS NULL
     AND (p.infirmerie_until IS NULL OR p.infirmerie_until <= v_at)
     AND NOT EXISTS (SELECT 1 FROM battle_bans b WHERE b.player_id = p.id AND b.missed_battle = v_prev);
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'royal_team', v_team);
END $$;

-- Le capitaine de la team à battre retire (ou remet) un RP, jusqu'à la clôture de la liste.
CREATE OR REPLACE FUNCTION public.battle_remove_royal(p_battle bigint, p_player uuid, p_removed boolean DEFAULT true) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE b battle_royale%ROWTYPE;
BEGIN
  SELECT * INTO b FROM battle_royale WHERE id = p_battle;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'introuvable'); END IF;
  IF NOT coalesce(_is_captain_of(auth.uid(), b.royal_team), false) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF _battle_now() >= b.lock_at THEN RETURN jsonb_build_object('ok', false, 'error', 'liste_figee'); END IF;
  UPDATE battle_royals SET removed = p_removed WHERE battle_id = p_battle AND player_id = p_player;
  RETURN jsonb_build_object('ok', FOUND);
END $$;

-- RP attaquants possibles (tous teams privées sauf la royale).
CREATE OR REPLACE FUNCTION public._battle_attackers(p_battle bigint)
RETURNS TABLE (player_id uuid, team_id uuid, idx integer, active boolean, placed boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT p.id, _team_of(p.id), i.idx,
         EXISTS (SELECT 1 FROM runs r WHERE r.player_id = p.id AND r.run_date > b.announce_at - interval '14 days' AND r.run_date <= b.announce_at),
         EXISTS (SELECT 1 FROM battle_places x WHERE x.battle_id = b.id AND x.attacker_id = p.id)
    FROM battle_royale b JOIN players p ON true JOIN player_index i ON i.player_id = p.id
   WHERE b.id = p_battle AND p.deleted_at IS NULL AND p.deletion_requested_at IS NULL
     AND (p.infirmerie_until IS NULL OR p.infirmerie_until <= b.start_at)
     AND _team_of(p.id) IS NOT NULL AND _team_of(p.id) <> b.royal_team AND NOT _team_is_open(_team_of(p.id))
     AND NOT EXISTS (SELECT 1 FROM battle_bans n WHERE n.player_id = p.id AND n.missed_battle = (SELECT max(id) FROM battle_royale WHERE status = 'done' AND id < b.id))
$$;

-- Places d'une team : 1 pour 2 RP actifs, arrondi au supérieur.
CREATE OR REPLACE FUNCTION public._battle_quota(p_battle bigint, p_team uuid) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS
$$ SELECT greatest(1, ceil(count(*) FILTER (WHERE active) / 2.0)::integer) FROM _battle_attackers(p_battle) WHERE team_id = p_team $$;

-- Le capitaine d'une team adverse place un de ses RP en face d'un RP royal.
CREATE OR REPLACE FUNCTION public.battle_place(p_battle bigint, p_royal uuid, p_attacker uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE b battle_royale%ROWTYPE; a record; v_ridx integer; v_open boolean;
BEGIN
  SELECT * INTO b FROM battle_royale WHERE id = p_battle FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'introuvable'); END IF;
  IF _battle_now() < b.lock_at OR _battle_now() >= b.start_at THEN RETURN jsonb_build_object('ok', false, 'error', 'placements_fermes'); END IF;
  SELECT * INTO a FROM _battle_attackers(p_battle) WHERE player_id = p_attacker;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'rp_non_eligible'); END IF;
  IF NOT coalesce(_is_captain_of(auth.uid(), a.team_id), false) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF a.placed THEN RETURN jsonb_build_object('ok', false, 'error', 'deja_place'); END IF;
  SELECT idx INTO v_ridx FROM battle_royals WHERE battle_id = p_battle AND player_id = p_royal AND NOT removed;
  IF v_ridx IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_indisponible'); END IF;
  IF (SELECT count(*) FROM battle_places WHERE battle_id = p_battle AND royal_id = p_royal) >= 4 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'duel_complet'); END IF;
  IF a.idx > v_ridx THEN   -- index de l'attaquant : inférieur ou égal à celui du RP royal
    RETURN jsonb_build_object('ok', false, 'error', 'index_hors_marge'); END IF;
  v_open := _battle_now() >= b.open_all_at;
  IF NOT v_open THEN
    IF EXISTS (SELECT 1 FROM battle_places WHERE battle_id = p_battle AND royal_id = p_royal AND team_id = a.team_id) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'team_deja_dans_ce_duel'); END IF;
    IF (SELECT count(*) FROM battle_places WHERE battle_id = p_battle AND team_id = a.team_id) >= _battle_quota(p_battle, a.team_id) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'quota_atteint'); END IF;
  END IF;
  INSERT INTO battle_places (battle_id, attacker_id, royal_id, team_id, idx, placed_by) VALUES (p_battle, p_attacker, p_royal, a.team_id, a.idx, auth.uid());
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION public.battle_unplace(p_battle bigint, p_attacker uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_team uuid; v_start timestamptz;
BEGIN
  SELECT x.team_id, b.start_at INTO v_team, v_start FROM battle_places x JOIN battle_royale b ON b.id = x.battle_id
   WHERE x.battle_id = p_battle AND x.attacker_id = p_attacker;
  IF v_team IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'introuvable'); END IF;
  IF NOT coalesce(_is_captain_of(auth.uid(), v_team), false) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF _battle_now() >= v_start THEN RETURN jsonb_build_object('ok', false, 'error', 'placements_fermes'); END IF;
  DELETE FROM battle_places WHERE battle_id = p_battle AND attacker_id = p_attacker;
  RETURN jsonb_build_object('ok', true);
END $$;

-- Chat « Battle » : capitaines des teams adverses seulement, jusqu'au coup d'envoi.
CREATE OR REPLACE FUNCTION public._battle_chat_ok(p_battle bigint) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  -- p_battle NULL = salon d'avant désignation : tous les capitaines de team privée, tant qu'aucune Battle n'est en cours.
  -- Une fois la team à battre désignée, le chat est celui de la Battle et elle n'y a pas accès.
  SELECT coalesce(NOT _team_is_open(_team_of(auth.uid())) AND _is_captain_of(auth.uid(), _team_of(auth.uid()))
    AND CASE WHEN p_battle IS NULL THEN NOT EXISTS (SELECT 1 FROM battle_royale WHERE status <> 'done')
             ELSE _team_of(auth.uid()) <> (SELECT royal_team FROM battle_royale WHERE id = p_battle) END, false)
$$;
DROP FUNCTION IF EXISTS public.battle_chat_post(bigint, text);
CREATE OR REPLACE FUNCTION public.battle_chat_post(p_battle bigint, p_body text, p_reply bigint DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF NOT coalesce(_battle_chat_ok(p_battle), false) THEN RETURN jsonb_build_object('ok', false, 'error', 'reserve_capitaines'); END IF;
  IF _battle_now() >= (SELECT start_at FROM battle_royale WHERE id = p_battle) THEN RETURN jsonb_build_object('ok', false, 'error', 'chat_ferme'); END IF;
  IF char_length(btrim(coalesce(p_body, ''))) NOT BETWEEN 1 AND 500 THEN RETURN jsonb_build_object('ok', false, 'error', 'message_invalide'); END IF;
  -- La réponse doit citer un message du même salon.
  INSERT INTO battle_chat (battle_id, author_id, team_id, body, reply_to_id) VALUES (p_battle, auth.uid(), _team_of(auth.uid()), btrim(p_body),
    (SELECT id FROM battle_chat WHERE id = p_reply AND battle_id IS NOT DISTINCT FROM p_battle));
  RETURN jsonb_build_object('ok', true);
END $$;

-- Les 50 derniers messages d'un salon, du plus ancien au plus récent.
CREATE OR REPLACE FUNCTION public._battle_chat_json(p_battle bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'mine', c.author_id = auth.uid(), 'name', p.username, 'avatar', p.avatar,
      'team', t.name, 'body', c.body, 'at', c.created_at,
      'reply', (SELECT jsonb_build_object('id', r.id, 'name', pr.username, 'body', r.body) FROM battle_chat r JOIN players pr ON pr.id = r.author_id WHERE r.id = c.reply_to_id)) ORDER BY c.id), '[]'::jsonb)
  FROM (SELECT * FROM battle_chat WHERE battle_id IS NOT DISTINCT FROM p_battle ORDER BY id DESC LIMIT 50) c
  JOIN players p ON p.id = c.author_id LEFT JOIN teams t ON t.id = c.team_id
$$;

-- Rafraîchissement du chat seul (toutes les 3 s, sans recalculer tout l'écran).
CREATE OR REPLACE FUNCTION public.battle_chat_list(p_battle bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT CASE WHEN coalesce(_battle_chat_ok(p_battle), false) THEN jsonb_build_object('ok', true, 'chat', _battle_chat_json(p_battle))
              ELSE jsonb_build_object('ok', false) END
$$;

-- Supprimer : l'auteur ou l'admin.
CREATE OR REPLACE FUNCTION public.battle_chat_delete(p_id bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  DELETE FROM battle_chat WHERE id = p_id AND (author_id = auth.uid() OR auth.uid() = '0cba7ec2-3d9d-4b08-9b51-280aa0c05a28'); -- admin (ADMIN_UID de l'appli)
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'Action impossible'); END IF;
  RETURN jsonb_build_object('ok', true);
END $$;

-- Score d'une Battle (en direct ou final) : RP royal contre la MOYENNE de ses attaquants.
CREATE OR REPLACE FUNCTION public._battle_duels(p_battle bigint)
RETURNS TABLE (royal_id uuid, royal_pts numeric, att_pts numeric, n_att integer, pr numeric, pa numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  WITH b AS (SELECT * FROM battle_royale WHERE id = p_battle),
  pts AS (SELECT r.player_id, sum(r.points)::numeric v FROM runs r, b
           WHERE r.run_date >= b.start_at AND r.run_date < b.end_at AND NOT coalesce(r.flagged, false) GROUP BY 1),
  d AS (SELECT br.player_id rid, coalesce(max(rp.v), 0) x, coalesce(avg(coalesce(ap.v, 0)) FILTER (WHERE bp.attacker_id IS NOT NULL), 0)
                 -- places vides : moyenne de l'attaque -15 % (1 vide), -30 % (2), -50 % (3)
                 * CASE count(bp.attacker_id) WHEN 3 THEN 0.85 WHEN 2 THEN 0.7 WHEN 1 THEN 0.5 ELSE 1 END y, count(bp.attacker_id)::integer n
          FROM battle_royals br LEFT JOIN battle_places bp ON bp.battle_id = br.battle_id AND bp.royal_id = br.player_id
          LEFT JOIN pts rp ON rp.player_id = br.player_id LEFT JOIN pts ap ON ap.player_id = bp.attacker_id
         WHERE br.battle_id = p_battle AND NOT br.removed GROUP BY br.player_id)
  -- Duel gagné 1 pt ; égalité parfaite : la défense (team royale) gagne. Aucun attaquant : rien.
  -- Aucun bonus défensif (à score inversé, mêmes points). Bonus offensif 0,25 (les deux camps) : victoire de plus de 40 %.
  SELECT rid, x, round(y), n,
    CASE WHEN n = 0 THEN 0 WHEN x >= y THEN CASE WHEN x > 0 AND (x - y) / x > 0.4 THEN 1.25 ELSE 1 END
         ELSE 0 END,
    CASE WHEN n = 0 OR x >= y THEN 0
         WHEN (y - x) / y > 0.4 THEN 1.25 ELSE 1 END
  FROM d
$$;

CREATE OR REPLACE FUNCTION public._battle_nyx(p_player uuid, p_amount integer) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $$
  UPDATE players SET nyx_balance = coalesce(nyx_balance, 0) + p_amount WHERE id = p_player;
  INSERT INTO wallet_tx (player_id, rpc_delta, nyx_delta, reason) VALUES (p_player, 0, p_amount, 'Battle Royale');
$$;

-- Clôture : score, NYX, Lands, privations.
CREATE OR REPLACE FUNCTION public.battle_resolve(p_battle bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE b battle_royale%ROWTYPE; v_sr numeric; v_sa numeric; v_win text; v_per integer; d record; a record;
        v_nyx integer := 0; v_lands integer[] := '{}'; v_idx integer; v_n integer;
BEGIN
  IF auth.uid() IS NOT NULL AND auth.uid() <> '0cba7ec2-3d9d-4b08-9b51-280aa0c05a28'::uuid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'forbidden'); END IF;
  SELECT * INTO b FROM battle_royale WHERE id = p_battle FOR UPDATE;
  IF NOT FOUND OR b.status <> 'live' THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_en_cours'); END IF;
  SELECT coalesce(sum(pr), 0), coalesce(sum(pa), 0) INTO v_sr, v_sa FROM _battle_duels(p_battle);
  -- Égalité : la team royale gagne (titre et NYX).
  v_win := CASE WHEN v_sa > v_sr THEN 'attack' ELSE 'royal' END;
  -- 96 NYX par duel, 120 si victoire nette (5 points d'écart ou plus) : divisibles par 1, 2, 3 et 4 attaquants.
  v_per := CASE WHEN abs(v_sr - v_sa) >= 5 THEN 120 ELSE 96 END;

  IF v_win = 'royal' THEN
    FOR a IN SELECT y.player_id FROM battle_royals y WHERE y.battle_id = p_battle AND NOT y.removed
        AND EXISTS (SELECT 1 FROM runs r WHERE r.player_id = y.player_id AND r.run_date >= b.start_at AND r.run_date < b.end_at AND r.points > 0 AND NOT coalesce(r.flagged, false)) LOOP
      PERFORM _battle_nyx(a.player_id, v_per); v_nyx := v_nyx + v_per;
    END LOOP;
  ELSIF v_win = 'attack' THEN
    FOR d IN SELECT * FROM _battle_duels(p_battle) WHERE att_pts > royal_pts AND n_att > 0 LOOP
      SELECT count(*) INTO v_n FROM battle_places x WHERE x.battle_id = p_battle AND x.royal_id = d.royal_id
        AND EXISTS (SELECT 1 FROM runs r WHERE r.player_id = x.attacker_id AND r.run_date >= b.start_at AND r.run_date < b.end_at AND r.points > 0 AND NOT coalesce(r.flagged, false));
      FOR a IN SELECT x.attacker_id FROM battle_places x WHERE x.battle_id = p_battle AND x.royal_id = d.royal_id
          AND EXISTS (SELECT 1 FROM runs r WHERE r.player_id = x.attacker_id AND r.run_date >= b.start_at AND r.run_date < b.end_at AND r.points > 0 AND NOT coalesce(r.flagged, false)) LOOP
        PERFORM _battle_nyx(a.attacker_id, v_per / v_n); v_nyx := v_nyx + v_per / v_n;
      END LOOP;
    END LOOP;
    -- 6 Lands perdues : d'abord les Lands de team, puis les LOCATIONS des RP (jamais les achetées),
    -- du plus gros locataire au plus petit, une par RP. Elles redeviennent libres.
    FOR v_idx IN SELECT idx FROM tour_lands WHERE status = 'team' AND team_id = b.royal_team AND NOT _land_locked(idx) ORDER BY random() LIMIT 6 LOOP
      v_lands := v_lands || v_idx;
    END LOOP;
    IF coalesce(array_length(v_lands, 1), 0) < 6 THEN
      FOR v_idx IN SELECT z.idx FROM (
          SELECT idx, holder_id, count(*) OVER (PARTITION BY holder_id) n, row_number() OVER (PARTITION BY holder_id ORDER BY random()) rn
            FROM tour_lands WHERE status = 'rented' AND type <> 'etape' AND _team_of(holder_id) = b.royal_team AND NOT _land_locked(idx)) z
          WHERE z.rn = 1 ORDER BY z.n DESC, z.holder_id LIMIT 6 - coalesce(array_length(v_lands, 1), 0) LOOP
        v_lands := v_lands || v_idx;
      END LOOP;
    END IF;
    UPDATE tour_lands SET status = 'free', team_id = NULL, holder_id = NULL, stars = 0, lease_months = 0, free_months_left = 0,
           rented_at = NULL, for_sale = false, sale_price = NULL, updated_at = now() WHERE idx = ANY (v_lands);
    -- Butin : classement par écart en % avec le RP royal (points propres), Premium ayant couru, duel gagné.
    IF coalesce(array_length(v_lands, 1), 0) > 0 THEN
      INSERT INTO battle_butin (battle_id, player_id, rank, until_at)
      SELECT p_battle, z.attacker_id, row_number() OVER (ORDER BY z.marge DESC, z.pts DESC, z.attacker_id), _battle_now() + interval '24 hours'
        FROM (SELECT x.attacker_id, s.pts, (s.pts - w.royal_pts) / s.pts AS marge
                FROM battle_places x JOIN _battle_duels(p_battle) w ON w.royal_id = x.royal_id AND w.att_pts > w.royal_pts
                JOIN players pl ON pl.id = x.attacker_id AND coalesce(pl.premium, false)
                CROSS JOIN LATERAL (SELECT sum(r.points)::numeric pts FROM runs r WHERE r.player_id = x.attacker_id
                       AND r.run_date >= b.start_at AND r.run_date < b.end_at AND NOT coalesce(r.flagged, false)) s
               WHERE x.battle_id = p_battle AND s.pts > 0) z
       ORDER BY z.marge DESC, z.pts DESC, z.attacker_id LIMIT 6;
      IF FOUND THEN UPDATE tour_lands SET status = 'butin' WHERE idx = ANY (v_lands); END IF;
    END IF;
  END IF;

  -- RP inscrit EN ATTAQUE qui n'a pas couru : manque la Battle suivante.
  INSERT INTO battle_bans (player_id, missed_battle)
  SELECT x.attacker_id, p_battle FROM battle_places x
   WHERE x.battle_id = p_battle AND NOT EXISTS (SELECT 1 FROM runs r WHERE r.player_id = x.attacker_id AND r.run_date >= b.start_at AND r.run_date < b.end_at AND r.points > 0)
  ON CONFLICT DO NOTHING;

  UPDATE battle_royale SET status = 'done', result = jsonb_build_object('royal', v_sr, 'attack', v_sa, 'winner', v_win,
         'nyx_per_duel', v_per, 'nyx_total', v_nyx, 'lands', to_jsonb(v_lands)) WHERE id = p_battle;
  RETURN jsonb_build_object('ok', true, 'winner', v_win, 'royal', v_sr, 'attack', v_sa, 'nyx_total', v_nyx, 'lands', to_jsonb(v_lands));
END $$;

-- Remet dans le jeu les Lands de butin : délai passé, ou tous les gagnants servis.
CREATE OR REPLACE FUNCTION public._battle_butin_release() RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $$
  UPDATE tour_lands t SET status = 'free', updated_at = now()
   WHERE t.status = 'butin' AND NOT EXISTS (SELECT 1 FROM battle_butin u JOIN battle_royale b ON b.id = u.battle_id
      WHERE u.taken_idx IS NULL AND u.until_at > _battle_now() AND b.result->'lands' @> to_jsonb(t.idx));
$$;

-- Un gagnant du butin loue une des Lands réservées, au tarif de location normal (mêmes règles que tour_pay_rent).
CREATE OR REPLACE FUNCTION public.battle_claim_land(p_battle bigint, p_idx integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_uid uuid := auth.uid(); u battle_butin%ROWTYPE; v_cost integer; v_balance integer;
BEGIN
  SELECT * INTO u FROM battle_butin WHERE battle_id = p_battle AND player_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_de_butin'); END IF;
  IF u.taken_idx IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'butin_deja_pris'); END IF;
  IF u.until_at <= _battle_now() THEN RETURN jsonb_build_object('ok', false, 'error', 'butin_expire'); END IF;
  PERFORM 1 FROM tour_lands WHERE idx = p_idx AND status = 'butin'
      AND EXISTS (SELECT 1 FROM battle_royale b WHERE b.id = p_battle AND b.result->'lands' @> to_jsonb(p_idx)) FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'land_deja_prise'); END IF;
  v_cost := _tour_prorata_rent();
  SELECT rpc_balance INTO v_balance FROM players WHERE id = v_uid FOR UPDATE;
  IF coalesce(v_balance, 0) < v_cost THEN RETURN jsonb_build_object('ok', false, 'error', 'insufficient_rpc', 'cost', v_cost); END IF;
  PERFORM credit_player(v_uid, -v_cost, 0, 'Battle Royale: butin, location Land #' || p_idx);
  UPDATE tour_lands SET status = 'rented', holder_id = v_uid, lease_months = 0, rented_at = now(), for_sale = false, sale_price = NULL, updated_at = now() WHERE idx = p_idx;
  UPDATE battle_butin SET taken_idx = p_idx WHERE battle_id = p_battle AND player_id = v_uid;
  PERFORM _battle_butin_release();
  RETURN jsonb_build_object('ok', true, 'cost', v_cost);
END $$;

-- Coup d'envoi : autoboost 72 h pour la team royale (protège du gel), les gels posés d'avance sautent.
CREATE OR REPLACE FUNCTION public._battle_start(p_battle bigint) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path TO 'public' AS $$
  UPDATE players p SET
     boost_activated_at = CASE WHEN p.boost_active_until > b.start_at THEN least(coalesce(p.boost_activated_at, b.start_at), b.start_at) ELSE b.start_at END,
     boost_active_until = b.end_at, gel_active_until = NULL, gel_activated_at = NULL
    FROM battle_royale b, battle_royals y
   WHERE b.id = p_battle AND y.battle_id = b.id AND y.player_id = p.id AND NOT y.removed;
  UPDATE battle_royale SET status = 'live' WHERE id = p_battle;
$$;

-- Fait avancer la Battle (cron toutes les 10 min). Annonce automatique si game_settings.battle_next_start est rempli.
CREATE OR REPLACE FUNCTION public.battle_tick() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE b battle_royale%ROWTYPE; v_next timestamptz; v_now timestamptz := _battle_now();
BEGIN
  PERFORM _battle_butin_release();
  SELECT * INTO b FROM battle_royale WHERE status <> 'done' ORDER BY id LIMIT 1;
  IF NOT FOUND THEN
    SELECT nullif(value, '')::timestamptz INTO v_next FROM game_settings WHERE key = 'battle_next_start';
    IF v_next IS NOT NULL AND v_now >= v_next - interval '6 days' AND v_now < v_next
       AND NOT EXISTS (SELECT 1 FROM battle_royale WHERE start_at = v_next) THEN PERFORM battle_announce(v_next); END IF;
    RETURN;
  END IF;
  IF b.status = 'announced' AND v_now >= b.lock_at THEN UPDATE battle_royale SET status = 'locked' WHERE id = b.id; b.status := 'locked'; END IF;
  IF b.status = 'locked' AND v_now >= b.start_at THEN PERFORM _battle_start(b.id); b.status := 'live'; END IF;
  -- 6 h de marge après la fin : les courses synchronisées en retard comptent.
  IF b.status = 'live' AND v_now >= b.end_at + interval '6 hours' THEN PERFORM battle_resolve(b.id); END IF;
END $$;

-- Tout ce que l'écran affiche.
CREATE OR REPLACE FUNCTION public.battle_state() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_uid uuid := auth.uid(); v_team uuid; v_cap boolean; b battle_royale%ROWTYPE; v_now timestamptz := _battle_now(); v_out jsonb; v_lobby jsonb := '{}';
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('enabled', false); END IF;
  v_team := _team_of(v_uid);
  v_cap := v_team IS NOT NULL AND coalesce(_is_captain_of(v_uid, v_team), false);
  SELECT * INTO b FROM battle_royale ORDER BY id DESC LIMIT 1;
  v_out := jsonb_build_object('enabled', true, 'now', v_now, 'team_id', v_team, 'is_captain', v_cap,
    'race', (SELECT jsonb_agg(to_jsonb(x) || jsonb_build_object('color', tc.color) ORDER BY x.score DESC, x.power DESC) FROM _battle_ranking(_battle_month_start(v_now), least(v_now, _battle_month_start(v_now) + interval '15 days')) x JOIN teams tc ON tc.id = x.team_id));
  IF coalesce(_battle_chat_ok(NULL), false) THEN
    v_lobby := jsonb_build_object('chat', _battle_chat_json(NULL));
  END IF;
  IF b.id IS NULL THEN RETURN v_out || v_lobby; END IF;
  -- La phase suit l'heure, sans attendre le passage du cron.
  IF b.status = 'announced' AND v_now >= b.lock_at THEN b.status := 'locked'; END IF;
  v_out := v_out || jsonb_build_object('battle', jsonb_build_object('id', b.id, 'status', b.status, 'royal_team', b.royal_team,
      'royal_name', (SELECT name FROM teams WHERE id = b.royal_team), 'royal', (SELECT jsonb_build_object('name', name, 'color', color, 'blason_index', blason_index) FROM teams WHERE id = b.royal_team), 'announce_at', b.announce_at, 'lock_at', b.lock_at,
      'open_all_at', b.open_all_at, 'start_at', b.start_at, 'end_at', b.end_at, 'result', b.result),
    'duels', (SELECT coalesce(jsonb_agg(jsonb_build_object('royal_id', y.player_id, 'name', p.username, 'premium', coalesce(p.premium, false), 'idx', y.idx, 'removed', y.removed,
          'pts', d.royal_pts, 'att_pts', d.att_pts, 'pr', d.pr, 'pa', d.pa, 
          'attackers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.attacker_id, 'name', pa.username, 'premium', coalesce(pa.premium, false), 'idx', x.idx, 'team_id', x.team_id, 'team', t.name, 'color', t.color, 'blason_index', t.blason_index,
                          'pts', (SELECT coalesce(sum(r.points), 0) FROM runs r WHERE r.player_id = x.attacker_id AND r.run_date >= b.start_at AND r.run_date < b.end_at AND NOT coalesce(r.flagged, false))) ORDER BY x.placed_at), '[]'::jsonb)
                          FROM battle_places x JOIN players pa ON pa.id = x.attacker_id JOIN teams t ON t.id = x.team_id
                         WHERE x.battle_id = b.id AND x.royal_id = y.player_id)) ORDER BY y.removed, y.idx DESC NULLS LAST), '[]'::jsonb)
        FROM battle_royals y JOIN players p ON p.id = y.player_id LEFT JOIN _battle_duels(b.id) d ON d.royal_id = y.player_id WHERE y.battle_id = b.id));
  IF v_cap AND v_team <> b.royal_team AND NOT _team_is_open(v_team) THEN
    v_out := v_out || jsonb_build_object('quota', _battle_quota(b.id, v_team),
      'used', (SELECT count(*) FROM battle_places WHERE battle_id = b.id AND team_id = v_team),
      'squad', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', a.player_id, 'name', p.username, 'idx', a.idx, 'placed', a.placed, 'active', a.active) ORDER BY a.idx DESC), '[]'::jsonb)
                  FROM _battle_attackers(b.id) a JOIN players p ON p.id = a.player_id WHERE a.team_id = v_team),
      'chat', _battle_chat_json(b.id));
  END IF;
  IF EXISTS (SELECT 1 FROM battle_butin WHERE battle_id = b.id) THEN
    v_out := v_out || jsonb_build_object('butin', jsonb_build_object(
      'until', (SELECT max(until_at) FROM battle_butin WHERE battle_id = b.id), 'cost', _tour_prorata_rent(),
      'me', (SELECT jsonb_build_object('rank', rank, 'taken', taken_idx) FROM battle_butin WHERE battle_id = b.id AND player_id = v_uid),
      'winners', (SELECT jsonb_agg(jsonb_build_object('name', p.username, 'rank', u.rank, 'taken', u.taken_idx) ORDER BY u.rank) FROM battle_butin u JOIN players p ON p.id = u.player_id WHERE u.battle_id = b.id),
      'lands', (SELECT jsonb_agg(jsonb_build_object('idx', t.idx, 'name', t.name, 'free', t.status = 'butin') ORDER BY t.idx) FROM tour_lands t WHERE b.result->'lands' @> to_jsonb(t.idx))));
  END IF;
  RETURN v_out || v_lobby;
END $$;

REVOKE EXECUTE ON FUNCTION _battle_ranking(timestamptz, timestamptz), _battle_attackers(bigint), _battle_quota(bigint, uuid),
  _battle_duels(bigint), _battle_nyx(uuid, integer), _battle_start(bigint), _battle_chat_ok(bigint), _battle_chat_json(bigint), _battle_butin_release(),
  battle_tick(), battle_announce(timestamptz), battle_resolve(bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION battle_state(), battle_place(bigint, uuid, uuid), battle_unplace(bigint, uuid),
  battle_remove_royal(bigint, uuid, boolean), battle_chat_post(bigint, text, bigint), battle_chat_list(bigint), battle_chat_delete(bigint), battle_claim_land(bigint, integer) TO authenticated;
REVOKE EXECUTE ON FUNCTION battle_state(), battle_place(bigint, uuid, uuid), battle_unplace(bigint, uuid),
  battle_remove_royal(bigint, uuid, boolean), battle_chat_post(bigint, text, bigint), battle_chat_list(bigint), battle_chat_delete(bigint), battle_claim_land(bigint, integer) FROM PUBLIC, anon;

-- aides internes : appelées seulement par les fonctions ci-dessus
REVOKE EXECUTE ON FUNCTION _battle_now(), _battle_month_start(timestamptz) FROM PUBLIC, anon, authenticated;
