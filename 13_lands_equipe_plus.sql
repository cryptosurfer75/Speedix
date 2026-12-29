-- SPEEDIX — « + » de la carte : la Land achetée appartient à la TEAM (décidé le 28/12/2026). NON APPLIQUÉ.
-- Coûts : 20 000 RPC + 10 NYX (le RP qui clique) ; loyer (mois en cours compris) sur la cagnotte. Limite : 5 « + » par team et par période.
--
-- AVANT MISE EN PROD, il manque pour les Lands d'équipe (status = 'team') :
--   1. le loyer mensuel prélevé sur la cagnotte (et sur le RP le plus riche si elle ne suffit pas) ;
--   2. la redevance d'un passage sur le Tour, versée à la cagnotte ;
--   3. leur mise en jeu dans les duels (capitaine défenseur d'office) et l'affichage sur le plateau du Tour.

ALTER TABLE tour_lands ADD COLUMN IF NOT EXISTS team_id uuid REFERENCES teams(id);

CREATE OR REPLACE FUNCTION public._team_upgrades_this_period(p_team uuid)
 RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT count(*)::integer FROM team_pot_tx
   WHERE team_id = p_team AND reason LIKE 'Agrandissement de territoire%'
     AND created_at >= (SELECT value::timestamptz FROM game_settings WHERE key = 'period_start')
$function$;
REVOKE ALL ON FUNCTION public._team_upgrades_this_period(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.tour_team_upgrade(p_commit boolean DEFAULT false)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  c_price constant integer := 20000; c_nyx constant integer := 10; c_max constant integer := 5;
  v_uid uuid := auth.uid(); v_team uuid; v_idx integer; v_pot bigint; v_nyx integer; v_rpc integer; v_rent integer; v_used integer; v_err text; v_info jsonb;
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'eligible', false, 'error', 'forbidden'); END IF;
  v_team := _team_of(v_uid);
  IF v_team IS NULL OR _team_is_open(v_team) OR NOT EXISTS (SELECT 1 FROM tour_lands l
       WHERE (l.type <> 'etape' AND l.status IN ('owned', 'rented') AND _team_of(l.holder_id) = v_team)
          OR (l.type = 'etape' AND l.etape_owner_id IS NOT NULL AND _team_of(l.etape_owner_id) = v_team)
          OR (l.status = 'team' AND l.team_id = v_team)) THEN
    RETURN jsonb_build_object('ok', false, 'eligible', false, 'error', 'team_non_eligible');
  END IF;
  IF p_commit THEN
    -- la ligne de la cagnotte sert de verrou : deux clics de la même team passent l'un après l'autre
    SELECT balance INTO v_pot FROM team_pots WHERE team_id = v_team FOR UPDATE;
    SELECT nyx_balance, rpc_balance INTO v_nyx, v_rpc FROM players WHERE id = v_uid FOR UPDATE;
    SELECT idx INTO v_idx FROM tour_lands WHERE status = 'reserve' AND type = 'normal' ORDER BY idx LIMIT 1 FOR UPDATE SKIP LOCKED;
  ELSE
    SELECT balance INTO v_pot FROM team_pots WHERE team_id = v_team;
    SELECT nyx_balance, rpc_balance INTO v_nyx, v_rpc FROM players WHERE id = v_uid;
    SELECT idx INTO v_idx FROM tour_lands WHERE status = 'reserve' AND type = 'normal' ORDER BY idx LIMIT 1;
  END IF;
  v_pot := COALESCE(v_pot, 0); v_nyx := COALESCE(v_nyx, 0); v_rpc := COALESCE(v_rpc, 0); v_rent := _tour_prorata_rent(); v_used := _team_upgrades_this_period(v_team);
  v_err := CASE
    WHEN v_used >= c_max THEN 'limite_periode'
    WHEN v_idx IS NULL THEN 'plus_de_land'
    WHEN v_pot < v_rent THEN 'cagnotte_insuffisante'
    WHEN v_rpc < c_price THEN 'insufficient_rpc'
    WHEN v_nyx < c_nyx THEN 'insufficient_nyx' END;
  v_info := jsonb_build_object('ok', v_err IS NULL, 'eligible', true, 'error', v_err, 'idx', v_idx, 'price', c_price, 'nyx_cost', c_nyx,
    'rent_cost', v_rent, 'pot', v_pot, 'nyx', v_nyx, 'rpc', v_rpc, 'left', GREATEST(0, c_max - v_used), 'max', c_max);
  IF NOT p_commit OR v_err IS NOT NULL THEN RETURN v_info; END IF;

  UPDATE tour_lands SET status = 'team', team_id = v_team, holder_id = NULL, lease_months = 0, rented_at = now(),
         for_sale = false, sale_price = null, updated_at = now() WHERE idx = v_idx;
  PERFORM credit_player(v_uid, -c_price, -c_nyx, 'Tour: agrandissement de territoire Land #' || v_idx);
  PERFORM _team_pot_add(v_team, 0, 'Agrandissement de territoire');   -- trace pour la limite par période
  PERFORM _team_pot_add(v_team, -v_rent, 'Loyer Land d''équipe #' || v_idx);
  RETURN v_info || jsonb_build_object('done', true);
END $function$;
REVOKE ALL ON FUNCTION public.tour_team_upgrade(boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.tour_team_upgrade(boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.duel_map_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('enabled', false); END IF;
  RETURN jsonb_build_object('enabled', true,
    'teams', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'color', t.color, 'blason_index', t.blason_index,
                         'n', c.n, 'own', c.own, 'etapes', c.etapes, 'loc', c.loc,
                         -- duels terminés gagnés / perdus par la team (vainqueur = résultat du combat ; le Joker n'y change rien)
                         'wins',   (SELECT count(*) FROM duels d WHERE d.status = 'done' AND ((d.attacker_team = t.id AND d.result->>'winner' = 'attackers') OR (d.defender_team = t.id AND d.result->>'winner' = 'defenders'))),
                         'losses', (SELECT count(*) FROM duels d WHERE d.status = 'done' AND ((d.attacker_team = t.id AND d.result->>'winner' = 'defenders') OR (d.defender_team = t.id AND d.result->>'winner' = 'attackers'))),
                         -- Lands gagnées en duel que la team détient ENCORE (case hachurée sur la carte, sans limite de durée)
                         'won', (SELECT count(DISTINCT x.land) FROM (SELECT CASE WHEN dd.final_att > dd.final_def THEN dd.target_idx ELSE dd.stake_idx END AS land
                                   FROM duels dd WHERE dd.lands_settled AND dd.final_att IS NOT NULL AND (dd.final_att > dd.final_def OR dd.receiver_id IS NOT NULL)
                                    AND CASE WHEN dd.final_att > dd.final_def THEN dd.attacker_team ELSE dd.defender_team END = t.id) x
                                   JOIN tour_lands tl ON tl.idx = x.land WHERE tl.status = 'rented' AND tl.holder_id IS NOT NULL AND _team_of(tl.holder_id) = t.id)
                                 + (SELECT count(*) FROM tour_lands tl WHERE tl.status = 'team' AND tl.team_id = t.id),
                         'grown', _team_upgrades_this_period(t.id),
                         'big', (SELECT count(*) FROM tour_lands tl WHERE tl.type = 'etape' AND tl.name = ANY(ARRAY['Amiens','Lille','Reims','Metz','Nancy','Strasbourg','Mulhouse','Besancon','Dijon','Lyon','Grenoble','Nice','Toulon','Marseille','Nimes','Montpellier','Toulouse','Bordeaux','Nantes','Angers','Le Mans']) AND _team_of(tl.etape_owner_id) = t.id)) ORDER BY c.n DESC, t.id)
                FROM (SELECT x.team_id, count(*) AS n, count(*) FILTER (WHERE x.kind IN ('owned', 'etape')) AS own,
                             count(*) FILTER (WHERE x.kind = 'etape') AS etapes, count(*) FILTER (WHERE x.kind = 'rented') AS loc
                        FROM (SELECT _team_of(l.holder_id) AS team_id, l.status AS kind FROM tour_lands l WHERE l.type <> 'etape' AND l.status IN ('owned', 'rented') AND l.holder_id IS NOT NULL
                              UNION ALL
                              SELECT _team_of(l.etape_owner_id), 'etape' FROM tour_lands l WHERE l.type = 'etape' AND l.etape_owner_id IS NOT NULL
                              UNION ALL
                              SELECT l.team_id, 'team' FROM tour_lands l WHERE l.status = 'team') x
                       WHERE x.team_id IS NOT NULL GROUP BY x.team_id) c JOIN teams t ON t.id = c.team_id AND t.invite_code IS DISTINCT FROM '__OPEN__'), '[]'::jsonb),
    'mine', (SELECT jsonb_build_object('own', count(*) FILTER (WHERE kind IN ('owned', 'etape')), 'etapes', count(*) FILTER (WHERE kind = 'etape'), 'loc', count(*) FILTER (WHERE kind = 'rented'))
               FROM (SELECT l.status AS kind FROM tour_lands l WHERE l.type <> 'etape' AND l.status IN ('owned', 'rented') AND l.holder_id = v_uid
                     UNION ALL SELECT 'etape' FROM tour_lands l WHERE l.type = 'etape' AND l.etape_owner_id = v_uid) y));
END $function$;

-- Règle des 4 fois (28/12/2026)
-- Puissance du territoire : location 10, Land d'équipe (gagnée en duel et encore détenue, ou « + ») 20, propriété 30, ville 60, métropole 120
CREATE OR REPLACE FUNCTION public._team_power(p_team uuid)
 RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH won AS (
    SELECT count(DISTINCT x.land)::integer n FROM (SELECT CASE WHEN dd.final_att > dd.final_def THEN dd.target_idx ELSE dd.stake_idx END AS land
        FROM duels dd WHERE dd.lands_settled AND dd.final_att IS NOT NULL AND (dd.final_att > dd.final_def OR dd.receiver_id IS NOT NULL)
         AND CASE WHEN dd.final_att > dd.final_def THEN dd.attacker_team ELSE dd.defender_team END = p_team) x
      JOIN tour_lands tl ON tl.idx = x.land WHERE tl.status = 'rented' AND _team_of(tl.holder_id) = p_team),
  l AS (
    SELECT count(*) FILTER (WHERE type <> 'etape' AND status = 'rented' AND _team_of(holder_id) = p_team)::integer loc,
           count(*) FILTER (WHERE type <> 'etape' AND status = 'owned' AND _team_of(holder_id) = p_team)::integer own,
           count(*) FILTER (WHERE status = 'team' AND team_id = p_team)::integer team,
           count(*) FILTER (WHERE type = 'etape' AND _team_of(etape_owner_id) = p_team AND NOT name = ANY(ARRAY['Amiens','Lille','Reims','Metz','Nancy','Strasbourg','Mulhouse','Besancon','Dijon','Lyon','Grenoble','Nice','Toulon','Marseille','Nimes','Montpellier','Toulouse','Bordeaux','Nantes','Angers','Le Mans']))::integer ville,
           count(*) FILTER (WHERE type = 'etape' AND _team_of(etape_owner_id) = p_team AND name = ANY(ARRAY['Amiens','Lille','Reims','Metz','Nancy','Strasbourg','Mulhouse','Besancon','Dijon','Lyon','Grenoble','Nice','Toulon','Marseille','Nimes','Montpellier','Toulouse','Bordeaux','Nantes','Angers','Le Mans']))::integer metro
      FROM tour_lands)
  SELECT (l.loc - won.n) * 10 + (won.n + l.team) * 20 + l.own * 30 + l.ville * 60 + l.metro * 120 FROM l, won
$function$;
REVOKE ALL ON FUNCTION public._team_power(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.duel_can_launch(p_idx integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid(); v_me players%ROWTYPE; v_land tour_lands%ROWTYPE; v_my_team uuid; v_def_team uuid; v_stake int; v_max int := tour_lease_max_periods();
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_logged_in'); END IF;
  IF NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'duels_off'); END IF;
  SELECT * INTO v_me FROM players WHERE id = v_uid;
  IF COALESCE(v_me.is_bot, false) THEN RETURN jsonb_build_object('ok', false, 'error', 'bot'); END IF;
  SELECT * INTO v_land FROM tour_lands WHERE idx = p_idx;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'land_inconnue'); END IF;
  IF v_land.status <> 'rented' OR v_land.type = 'etape' OR v_land.holder_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'seules_les_locations_sont_en_jeu'); END IF;
  -- Mode test (« admin ») : aucun vrai RP ne peut être visé — seulement les Lands de bots ou celles du compte admin
  IF _duels_mode() = 'admin' AND v_land.holder_id <> '0cba7ec2-3d9d-4b08-9b51-280aa0c05a28'::uuid
     AND NOT COALESCE((SELECT is_bot FROM players WHERE id = v_land.holder_id), false) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'mode_test_cibles_bots'); END IF;
  IF EXISTS (SELECT 1 FROM duel_pauses WHERE idx = p_idx AND until > now()) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_en_pause'); END IF;
  v_my_team := _team_of(v_uid); v_def_team := _team_of(v_land.holder_id);
  IF v_my_team IS NULL OR _team_is_open(v_my_team) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_de_team'); END IF;
  IF v_def_team IS NULL OR _team_is_open(v_def_team) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_sans_team'); END IF;
  IF v_def_team = v_my_team THEN RETURN jsonb_build_object('ok', false, 'error', 'meme_team'); END IF;
  -- T1 / T2 (équipe et son extension « … 2 », parent_team_id) = même famille : pas de duel entre elles
  IF COALESCE((SELECT parent_team_id FROM teams WHERE id = v_my_team), v_my_team) = COALESCE((SELECT parent_team_id FROM teams WHERE id = v_def_team), v_def_team) THEN RETURN jsonb_build_object('ok', false, 'error', 'meme_famille'); END IF;
  IF _duel_of_player(v_uid) IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'deja_engage'); END IF;
  IF _land_locked(p_idx) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_deja_en_duel'); END IF;
  IF _duel_of_player(v_land.holder_id) IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'defenseur_deja_engage'); END IF;
  -- RP en infirmerie (blessé / indisponible) : ne peut pas se défendre -> sa Land ne peut pas être attaquée
  IF COALESCE((SELECT infirmerie_until FROM players WHERE id = v_land.holder_id), '-infinity'::timestamptz) > now() THEN RETURN jsonb_build_object('ok', false, 'error', 'defenseur_en_infirmerie'); END IF;
  -- règle des 4 fois : une team 4 fois plus puissante ne peut pas attaquer
  IF _team_power(v_my_team) >= 4 * _team_power(v_def_team) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'adversaire_trop_faible'); END IF;
  -- mise = dernière location, hors Lands verrouillées et hors bail 4/4 (échéance)
  SELECT idx INTO v_stake FROM tour_lands
   WHERE holder_id = v_uid AND status = 'rented' AND type <> 'etape' AND COALESCE(lease_months, 0) < v_max AND NOT _land_locked(idx)
   ORDER BY rented_at DESC NULLS LAST, idx DESC LIMIT 1;
  IF v_stake IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error',
      CASE WHEN EXISTS (SELECT 1 FROM tour_lands WHERE holder_id = v_uid AND status = 'rented' AND COALESCE(lease_months, 0) >= v_max AND NOT _land_locked(idx))
           THEN 'bail_arrive_a_echeance' ELSE 'aucune_location_a_miser' END);
  END IF;
  IF NOT _can_hold_more(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'plafond_locations_atteint'); END IF;
  IF _joker_price(v_my_team) > _team_pot(v_my_team) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'cagnotte_insuffisante_pour_lancer', 'price', _joker_price(v_my_team), 'pot', _team_pot(v_my_team));
  END IF;
  IF (SELECT count(*) FROM duels WHERE status = 'active' AND (attacker_team = v_my_team OR defender_team = v_my_team)) >= LEAST(5, _team_trios(v_my_team)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'team_au_max_en_attaque', 'max', LEAST(5, _team_trios(v_my_team))); END IF;
  IF (SELECT count(*) FROM duels WHERE status = 'active' AND (attacker_team = v_def_team OR defender_team = v_def_team)) >= LEAST(5, _team_trios(v_def_team)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'team_adverse_au_max_en_defense', 'max', LEAST(5, _team_trios(v_def_team))); END IF;
  RETURN jsonb_build_object('ok', true, 'stake', v_stake, 'defender', v_land.holder_id, 'defender_team', v_def_team);
END $function$;
