-- SPEEDIX — LANDS D'ÉQUIPE : loyer, redevance, duels (décidé les 28 et 29/12/2026). NON APPLIQUÉ, NON TESTÉ. À passer APRÈS 13 et 14.
-- Redevance d'une Land d'équipe : 800 RPC, versés à la cagnotte. Tout le monde la paie (bots et pilote auto compris).

CREATE OR REPLACE FUNCTION public._team_rent_charge()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_month text := to_char(now(), 'YYYY-MM');
  v_per integer := EXTRACT(day FROM (date_trunc('month', now()) + interval '1 month' - interval '1 day'))::int * 165;
  t record; m record; v_due bigint; v_pot bigint; v_from bigint; v_rest bigint; v_take bigint; v_reason text;
BEGIN
  v_reason := 'Loyer Lands d''équipe ' || v_month;
  FOR t IN SELECT team_id, count(*) AS n FROM tour_lands WHERE status = 'team' AND team_id IS NOT NULL
             AND (rented_at IS NULL OR to_char(rented_at, 'YYYY-MM') <> v_month) AND NOT _land_locked(idx) GROUP BY team_id LOOP
    IF EXISTS (SELECT 1 FROM team_pot_tx WHERE team_id = t.team_id AND reason = v_reason) THEN CONTINUE; END IF;   -- un seul prélèvement par mois
    v_due := t.n * v_per;
    SELECT COALESCE((SELECT balance FROM team_pots WHERE team_id = t.team_id FOR UPDATE), 0) INTO v_pot;
    IF EXTRACT(day FROM now()) < 5 THEN   -- prévenir à l'avance si la cagnotte ne suffira pas (une fois par mois)
      IF v_pot < v_due THEN
        FOR m IN SELECT tm.player_id FROM team_members tm WHERE _team_of(tm.player_id) = t.team_id AND tm.role = 'capitaine'
                   AND NOT EXISTS (SELECT 1 FROM duel_notifications n WHERE n.player_id = tm.player_id AND n.duel_id IS NULL AND n.created_at >= date_trunc('month', now())) LOOP
          PERFORM _duel_notify(m.player_id, NULL, 'info', 'Le 5, le loyer des Lands d''équipe sera de ' || v_due || ' RPC et la cagnotte n''en a que ' || v_pot || '. Le reste sera pris au RP le plus riche de la team.');
        END LOOP;
      END IF;
      CONTINUE;
    END IF;
    v_from := LEAST(v_pot, v_due); v_rest := v_due - v_from;
    PERFORM _team_pot_add(t.team_id, -v_from, v_reason);
    FOR m IN SELECT p.id, p.rpc_balance FROM team_members tm JOIN players p ON p.id = tm.player_id
              WHERE _team_of(tm.player_id) = t.team_id AND COALESCE(p.rpc_balance, 0) > 0 ORDER BY p.rpc_balance DESC LOOP
      EXIT WHEN v_rest <= 0;
      v_take := LEAST(v_rest, m.rpc_balance);
      PERFORM credit_player(m.id, (-v_take)::int, 0, 'Loyer Lands d''équipe (cagnotte insuffisante)');
      PERFORM _duel_notify(m.id, NULL, 'info', 'La cagnotte ne suffisait pas : ' || v_take || ' RPC ont été pris sur ton compte pour le loyer des Lands d''équipe.');
      v_rest := v_rest - v_take;
    END LOOP;
  END LOOP;
END $function$;
REVOKE ALL ON FUNCTION public._team_rent_charge() FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.tour_charge_rent()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_month text := to_char(now(), 'YYYY-MM');
  v_player record;
  v_status jsonb;
  v_amount integer;
  v_per_land integer;
  v_count integer;
  v_balance integer;
  v_keep integer;
  v_charged integer := 0;
  v_released integer := 0;
  v_max integer := tour_lease_max_periods();
  v_exp integer;
BEGIN
  FOR v_player IN
    SELECT DISTINCT holder_id AS id FROM tour_lands
    WHERE status='rented' AND COALESCE(free_months_left,0)=0 AND holder_id IS NOT NULL
  LOOP
    v_status := tour_rent_status(v_player.id);
    IF NOT (v_status->>'pending')::boolean THEN CONTINUE; END IF;
    IF (v_status->>'days_left')::int > 0 THEN CONTINUE; END IF;

    v_amount   := (v_status->>'amount')::int;
    v_per_land := (v_status->>'per_land')::int;
    v_count    := (v_status->>'lands_count')::int;
    v_exp      := COALESCE((v_status->>'expiring_count')::int, 0);
    SELECT rpc_balance INTO v_balance FROM players WHERE id = v_player.id FOR UPDATE;

    -- Bail terminé (4 périodes) et Land pas achetée dans les 48 h : remise en jeu, sans loyer.
    IF v_exp > 0 THEN
      UPDATE tour_lands SET status='free', holder_id=null, stars=0, lease_months=0, free_months_left=0,
             for_sale=false, sale_price=null, updated_at=now()
        WHERE holder_id = v_player.id AND status='rented' AND COALESCE(free_months_left,0)=0
          AND COALESCE(lease_months,0) >= v_max
          AND (rented_at IS NULL OR to_char(rented_at,'YYYY-MM') <> v_month) AND NOT _land_locked(idx);
      v_released := v_released + v_exp;
    END IF;

    IF v_count = 0 THEN
      v_keep := 0;
    ELSIF v_balance >= v_amount THEN
      v_keep := v_count;
    ELSE
      -- Il garde autant de Lands qu'il peut en payer ; le reste est libéré tout de suite (baux les plus jeunes d'abord).
      v_keep := LEAST(v_count, GREATEST(0, v_balance / v_per_land));
      UPDATE tour_lands SET status='free', holder_id=null, stars=0, lease_months=0, free_months_left=0,
             for_sale=false, sale_price=null, updated_at=now()
        WHERE idx IN (
          SELECT idx FROM tour_lands
          WHERE holder_id = v_player.id AND status='rented' AND COALESCE(free_months_left,0)=0
            AND (rented_at IS NULL OR to_char(rented_at,'YYYY-MM') <> v_month) AND NOT _land_locked(idx)
            AND COALESCE(lease_months,0) < v_max
          ORDER BY COALESCE(lease_months,0) ASC, rented_at DESC NULLS LAST, idx DESC
          LIMIT (v_count - v_keep));
      v_released := v_released + (v_count - v_keep);
    END IF;

    IF v_keep > 0 THEN
      PERFORM credit_player(v_player.id, -(v_keep * v_per_land), 0,
        CASE WHEN v_keep = v_count THEN 'Loyer Tour mensuel (prelevement auto)'
             ELSE 'Loyer Tour mensuel (prelevement auto, '||(v_count - v_keep)||' Land(s) liberee(s) faute de RPC)' END);
      UPDATE tour_lands SET lease_months = COALESCE(lease_months,0) + 1, updated_at = now()
        WHERE holder_id = v_player.id AND status='rented' AND COALESCE(free_months_left,0)=0
          AND COALESCE(lease_months,0) < v_max
          AND (rented_at IS NULL OR to_char(rented_at, 'YYYY-MM') <> v_month) AND NOT _land_locked(idx);
      v_charged := v_charged + 1;
    END IF;
    UPDATE players SET tour_rent_last_charged_month = v_month, tour_rent_notice_started_at = null WHERE id = v_player.id;
  END LOOP;

  PERFORM _team_rent_charge();   -- Lands d'équipe : même loyer, pris sur la cagnotte
  RETURN jsonb_build_object('ok', true, 'charged', v_charged, 'released', v_released, 'month', v_month);
END;
$function$;

CREATE OR REPLACE FUNCTION public._tour_collect_toll(p_player_id uuid, p_idx integer, p_owner uuid, p_amount integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE v_name text; v_team uuid;
BEGIN
  UPDATE players SET rpc_balance = rpc_balance - p_amount WHERE id = p_player_id;
  INSERT INTO wallet_tx (player_id, rpc_delta, nyx_delta, reason)
    VALUES (p_player_id, -p_amount, 0, 'Redevance Land n'||chr(176)||p_idx);
  SELECT team_id INTO v_team FROM tour_lands WHERE idx = p_idx AND status = 'team';
  IF v_team IS NOT NULL THEN   -- Land d'équipe : la redevance va dans la cagnotte
    PERFORM _team_pot_add(v_team, p_amount, 'Redevance Land n°' || p_idx);
  ELSIF p_owner IS NOT NULL AND EXISTS (SELECT 1 FROM players WHERE id = p_owner) THEN
    UPDATE players SET rpc_balance = rpc_balance + p_amount WHERE id = p_owner;
    INSERT INTO wallet_tx (player_id, rpc_delta, nyx_delta, reason)
      VALUES (p_owner, p_amount, 0, 'Redevance percue Land n'||chr(176)||p_idx);
    SELECT username INTO v_name FROM players WHERE id = p_player_id;
    INSERT INTO tour_notifications (player_id, type, land_idx, other_player_name, rpc_amount)
      VALUES (p_owner, 'rent', p_idx, COALESCE(v_name,'Un RP'), p_amount);
  ELSE
    UPDATE tour_jackpot SET rpc = rpc + p_amount, updated_at = now() WHERE id = 1;
  END IF;
  UPDATE tour_lands SET visits = COALESCE(visits,0)+1, earned = COALESCE(earned,0)+p_amount, updated_at = now() WHERE idx = p_idx;
END;
$function$;

CREATE OR REPLACE FUNCTION public.tour_pay_toll(p_player_id uuid, p_idx integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_land tour_lands%ROWTYPE; v_owner_id uuid; v_amount integer; v_balance integer;
BEGIN
  IF auth.uid() IS DISTINCT FROM p_player_id THEN RETURN jsonb_build_object('ok', false, 'error', 'forbidden'); END IF;
  SELECT * INTO v_land FROM tour_lands WHERE idx = p_idx FOR UPDATE;
  IF v_land IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'invalid_land'); END IF;
  IF v_land.status NOT IN ('rented','owned','team') AND v_land.etape_owner_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_occupied');
  END IF;
  v_owner_id := COALESCE(v_land.etape_owner_id, v_land.holder_id);
  IF (v_land.status <> 'team' AND (v_owner_id IS NULL OR v_owner_id = p_player_id)) OR (v_land.status = 'team' AND v_land.team_id IS NOT DISTINCT FROM _team_of(p_player_id)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'own_land');
  END IF;
  v_amount := CASE WHEN v_land.status = 'team' THEN 800 ELSE tour_land_toll(v_land.etape_owner_id IS NOT NULL, v_land.stars, v_land.status = 'rented') END;
  SELECT rpc_balance INTO v_balance FROM players WHERE id = p_player_id FOR UPDATE;
  IF v_balance IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'invalid_player'); END IF;
  IF v_balance < v_amount THEN
    UPDATE players SET tour_debt_rpc = v_amount, tour_debt_kind = 'toll', tour_debt_idx = p_idx, tour_debt_owner = v_owner_id
      WHERE id = p_player_id AND COALESCE(tour_debt_rpc, 0) = 0;
    RETURN jsonb_build_object('ok', false, 'error', 'insufficient_rpc', 'amount', v_amount, 'balance', v_balance);
  END IF;
  PERFORM _tour_collect_toll(p_player_id, p_idx, v_owner_id, v_amount);
  RETURN jsonb_build_object('ok', true, 'amount', v_amount, 'paid', v_amount, 'owner_id', v_owner_id);
END;
$function$;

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
  IF v_land.status NOT IN ('rented', 'team') OR v_land.type = 'etape' OR (v_land.status = 'rented' AND v_land.holder_id IS NULL) THEN RETURN jsonb_build_object('ok', false, 'error', 'seules_les_locations_sont_en_jeu'); END IF;
  -- Mode test (« admin ») : aucun vrai RP ne peut être visé — seulement les Lands de bots ou celles du compte admin
  IF _duels_mode() = 'admin' AND v_land.holder_id <> '0cba7ec2-3d9d-4b08-9b51-280aa0c05a28'::uuid
     AND NOT COALESCE((SELECT is_bot FROM players WHERE id = v_land.holder_id), false) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'mode_test_cibles_bots'); END IF;
  IF EXISTS (SELECT 1 FROM duel_pauses WHERE idx = p_idx AND until > now()) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_en_pause'); END IF;
  -- LAND D'ÉQUIPE : le capitaine est défié en premier ; s'il est pris (duel ou infirmerie), un RP de la team au hasard
  IF v_land.status = 'team' THEN
    SELECT tm.player_id INTO v_land.holder_id FROM team_members tm JOIN players p ON p.id = tm.player_id
     WHERE _team_of(tm.player_id) = v_land.team_id AND _duel_of_player(tm.player_id) IS NULL AND COALESCE(p.infirmerie_until, '-infinity'::timestamptz) <= now()
     ORDER BY (tm.role = 'capitaine') DESC, random() LIMIT 1;
    IF v_land.holder_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'defenseur_deja_engage'); END IF;
  END IF;
  v_my_team := _team_of(v_uid); v_def_team := _team_of(v_land.holder_id);
  -- TERRE SAUVAGE (locataire sans team ou en Team Open) : tête à tête, ouvert à tout RP, même sans team ou de la même Team Open
  IF v_def_team IS NULL OR _team_is_open(v_def_team) THEN
    IF v_land.holder_id = v_uid THEN RETURN jsonb_build_object('ok', false, 'error', 'ta_land'); END IF;
    IF _duel_of_player(v_uid) IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'deja_engage'); END IF;
    IF _land_locked(p_idx) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_deja_en_duel'); END IF;
    IF _duel_of_player(v_land.holder_id) IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'defenseur_deja_engage'); END IF;
    IF COALESCE((SELECT infirmerie_until FROM players WHERE id = v_land.holder_id), '-infinity'::timestamptz) > now() THEN RETURN jsonb_build_object('ok', false, 'error', 'defenseur_en_infirmerie'); END IF;
    SELECT idx INTO v_stake FROM tour_lands WHERE holder_id = v_uid AND status = 'rented' AND type <> 'etape' AND COALESCE(lease_months, 0) < v_max AND NOT _land_locked(idx)
     ORDER BY rented_at DESC NULLS LAST, idx DESC LIMIT 1;
    IF v_stake IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'aucune_location_a_miser'); END IF;
    IF NOT _can_hold_more(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'plafond_locations_atteint'); END IF;
    RETURN jsonb_build_object('ok', true, 'wild', true, 'stake', v_stake, 'defender', v_land.holder_id, 'defender_team', NULL);
  END IF;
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
  IF (SELECT count(*) FROM duels WHERE status = 'active' AND NOT wild AND (attacker_team = v_my_team OR defender_team = v_my_team)) >= LEAST(5, _team_trios(v_my_team)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'team_au_max_en_attaque', 'max', LEAST(5, _team_trios(v_my_team))); END IF;
  IF (SELECT count(*) FROM duels WHERE status = 'active' AND NOT wild AND (attacker_team = v_def_team OR defender_team = v_def_team)) >= LEAST(5, _team_trios(v_def_team)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'team_adverse_au_max_en_defense', 'max', LEAST(5, _team_trios(v_def_team))); END IF;
  RETURN jsonb_build_object('ok', true, 'stake', v_stake, 'defender', v_land.holder_id, 'defender_team', v_def_team);
END $function$;

CREATE OR REPLACE FUNCTION public.duel_launch(p_idx integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid(); v_can jsonb; v_id bigint; v_land tour_lands%ROWTYPE; v_my_team uuid; v_name text; v_team_name text; v_m record; v_wild boolean;
BEGIN
  PERFORM 1 FROM tour_lands WHERE idx = p_idx FOR UPDATE;   -- sérialise 2 lancements simultanés sur la même Land
  v_can := duel_can_launch(p_idx);
  IF NOT (v_can->>'ok')::boolean THEN RETURN v_can; END IF;
  SELECT * INTO v_land FROM tour_lands WHERE idx = p_idx;
  v_land.holder_id := (v_can->>'defender')::uuid;   -- Land d'équipe : le défenseur désigné (capitaine ou RP au hasard)
  v_my_team := _team_of(v_uid); v_wild := COALESCE((v_can->>'wild')::boolean, false);
  IF v_wild AND v_my_team IS NOT NULL AND _team_is_open(v_my_team) THEN v_my_team := NULL; END IF;
  INSERT INTO duels (attacker_team, defender_team, stake_idx, target_idx, launcher_id, holder_id, end_at, resolve_at, wild)
  VALUES (v_my_team, (v_can->>'defender_team')::uuid, (v_can->>'stake')::int, p_idx, v_uid, v_land.holder_id,
          now() + _duel_fight_interval(), now() + _duel_fight_interval() + _duel_joker_window(), v_wild)
  RETURNING id INTO v_id;
  INSERT INTO duel_members (duel_id, player_id, side, role) VALUES (v_id, v_uid, 'att', 'launcher'), (v_id, v_land.holder_id, 'def', 'holder');
  IF v_wild THEN
    PERFORM _duel_notify(v_land.holder_id, v_id, 'defi', 'Ta Land n°' || p_idx || ' est en terre sauvage : ' || COALESCE((SELECT username FROM players WHERE id = v_uid), 'un RP') || ' te lance un duel en tête à tête. 72 h pour marquer plus de points que lui : cours !');
    RETURN jsonb_build_object('ok', true, 'duel_id', v_id, 'wild', true);
  END IF;
  SELECT username INTO v_name FROM players WHERE id = v_uid; SELECT name INTO v_team_name FROM teams WHERE id = v_my_team;
  PERFORM _duel_notify(v_land.holder_id, v_id, 'defi', 'Un duel vient d''être lancé sur ton territoire ! ' || COALESCE(v_name, 'Un RP') || ' (' || COALESCE(v_team_name, '?') || ') vise ta Land n°' || p_idx || '. Tu as 72 h pour défendre : rejoins le duel avec ta team !');
  -- les DEUX équipes sont prévenues du départ (renforts possibles) ; les RP déjà engagés dans un autre duel et les bots sont ignorés
  FOR v_m IN SELECT tm.player_id, (_team_of(tm.player_id) = v_my_team) AS is_att FROM team_members tm
              WHERE _team_of(tm.player_id) IN (v_my_team, (v_can->>'defender_team')::uuid) AND tm.player_id NOT IN (v_uid, v_land.holder_id) AND _duel_of_player(tm.player_id) IS NULL LOOP
    IF v_m.is_att THEN
      PERFORM _duel_notify(v_m.player_id, v_id, 'info', 'Ton équipe vient de lancer un duel : ' || COALESCE(v_name, 'Un RP') || ' attaque la Land n°' || p_idx || '. Rejoins le duel pour aider ta team !');
    ELSE
      PERFORM _duel_notify(v_m.player_id, v_id, 'defi', 'Un duel vient d''être lancé contre ta team : ' || COALESCE(v_name, 'Un RP') || ' (' || COALESCE(v_team_name, '?') || ') vise la Land n°' || p_idx || '. Viens défendre !');
    END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'duel_id', v_id);
END $function$;

CREATE OR REPLACE FUNCTION public._duel_settle_lands(p_duel bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  d duels%ROWTYPE; l jsonb; v_att_wins boolean; v_receiver uuid; w record; v_score text; v_txt text; v_win text; v_burn bigint; v_team uuid; v_who uuid; v_idx int;
BEGIN
  SELECT * INTO d FROM duels WHERE id = p_duel FOR UPDATE;
  IF NOT FOUND OR d.status <> 'active' OR d.lands_settled THEN RETURN; END IF;
  IF d.wild THEN   -- tête à tête : la Land en jeu va au vainqueur, ou à sa team privée (égalité : le locataire gagne)
    UPDATE duel_members SET final_pts = _duel_member_pts(p_duel, player_id) WHERE duel_id = p_duel AND final_pts IS NULL;
    UPDATE duels SET final_att = _duel_side_pts(p_duel, 'att'), final_def = _duel_side_pts(p_duel, 'def') WHERE id = p_duel;
    SELECT * INTO d FROM duels WHERE id = p_duel;
    v_att_wins := NOT d.forced_draw AND d.final_att > d.final_def;
    IF NOT d.forced_draw THEN
      v_who := CASE WHEN v_att_wins THEN d.launcher_id ELSE d.holder_id END;
      v_idx := CASE WHEN v_att_wins THEN d.target_idx ELSE d.stake_idx END;
      v_team := _team_of(v_who);
      IF v_team IS NOT NULL AND NOT _team_is_open(v_team) THEN
        UPDATE tour_lands SET status = 'team', team_id = v_team, holder_id = NULL, rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
               for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = v_idx;
      ELSIF _can_hold_more(v_who) THEN
        UPDATE tour_lands SET status = 'rented', holder_id = v_who, rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
               for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = v_idx;
      ELSE
        UPDATE tour_lands SET status = 'free', holder_id = NULL, lease_months = 0, free_months_left = 0, stars = 0,
               for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = v_idx;
      END IF;
      IF NOT v_att_wins THEN
        INSERT INTO duel_pauses (idx, until) VALUES (d.target_idx, now() + interval '48 hours') ON CONFLICT (idx) DO UPDATE SET until = EXCLUDED.until;
      END IF;
    END IF;
    UPDATE duels SET lands_settled = true, end_notified = true, receiver_id = CASE WHEN NOT d.forced_draw AND NOT v_att_wins THEN d.holder_id END WHERE id = p_duel;
    FOR w IN SELECT player_id, side FROM duel_members WHERE duel_id = p_duel LOOP
      PERFORM _duel_notify(w.player_id, p_duel, CASE WHEN d.forced_draw THEN 'info' WHEN (w.side = 'att') = v_att_wins THEN 'victoire' ELSE 'defaite' END,
        'Duel en terre sauvage terminé : ' || d.final_att || ' – ' || d.final_def || '. ' || CASE WHEN d.forced_draw THEN 'Match nul.' WHEN (w.side = 'att') = v_att_wins THEN 'Victoire ! La Land n°' || v_idx || ' est à toi (ou à ta team).' ELSE 'Défaite : la Land n°' || v_idx || ' passe chez ton adversaire.' END);
    END LOOP;
    RETURN;
  END IF;
  IF d.forced_draw THEN   -- MATCH NUL : on fige les scores, on prévient tout le monde, aucune Land ne change de main
    UPDATE duel_members SET final_pts = _duel_member_pts(p_duel, player_id) WHERE duel_id = p_duel AND final_pts IS NULL;
    UPDATE duels SET final_att = _duel_side_pts(p_duel, 'att'), final_def = _duel_side_pts(p_duel, 'def'), lands_settled = true, end_notified = true WHERE id = p_duel;
    SELECT * INTO d FROM duels WHERE id = p_duel;
    FOR w IN SELECT player_id FROM duel_members WHERE duel_id = p_duel LOOP
      PERFORM _duel_notify(w.player_id, p_duel, 'info', 'Duel terminé : ' || (SELECT name FROM teams WHERE id = d.attacker_team) || ' ' || d.final_att || ' – ' || d.final_def || ' ' || (SELECT name FROM teams WHERE id = d.defender_team) || '. Match nul : personne ne gagne, personne ne perd. Les Lands n°' || d.target_idx || ' et n°' || d.stake_idx || ' ne changent pas de main.');
    END LOOP;
    RETURN;
  END IF;
  UPDATE duel_members SET final_pts = _duel_member_pts(p_duel, player_id) WHERE duel_id = p_duel AND final_pts IS NULL;   -- points de chaque membre figés à la fin : une course synchronisée après ne compte plus nulle part
  l := _duel_loss(p_duel);
  UPDATE duels SET final_att = (l->>'att')::int, final_def = (l->>'def')::int WHERE id = p_duel;   -- figés : plus rien ne peut changer le résultat
  v_att_wins := (l->>'att')::int > (l->>'def')::int; v_burn := (l->>'paid')::bigint;
  v_win := CASE WHEN _duel_joker_window() >= interval '1 hour' THEN '1 h' ELSE '5 min' END;
  v_score := 'Duel terminé : ' || (SELECT name FROM teams WHERE id = d.attacker_team) || ' ' || (l->>'att') || ' – ' || (l->>'def') || ' ' || (SELECT name FROM teams WHERE id = d.defender_team) || '. ';
  -- toute Land gagnée en duel devient une Land d'équipe (décidé le 28/12) ; le lanceur gagnant touche 20 NYX
  IF v_att_wins THEN
    UPDATE tour_lands SET status = 'team', team_id = d.attacker_team, holder_id = NULL, rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
           for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = d.target_idx;
    PERFORM credit_player(d.launcher_id, 0, 20, 'Duel : attaque gagnée');
  ELSE
    UPDATE tour_lands SET status = 'team', team_id = d.defender_team, holder_id = NULL, rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
           for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = d.stake_idx;
    v_receiver := d.holder_id;   -- simple marque « défense gagnée avec Land prise »
    INSERT INTO duel_pauses (idx, until) VALUES (d.target_idx, now() + interval '48 hours')
      ON CONFLICT (idx) DO UPDATE SET until = EXCLUDED.until;   -- pause 48 h de la Land attaquée
  END IF;
  UPDATE duels SET lands_settled = true, receiver_id = v_receiver, end_notified = true WHERE id = p_duel;

  FOR w IN SELECT player_id, side FROM duel_members WHERE duel_id = p_duel LOOP
    v_team := CASE WHEN w.side = 'att' THEN d.attacker_team ELSE d.defender_team END;
    IF (w.side = 'att') = v_att_wins THEN  -- camp gagnant
      v_txt := v_score || CASE WHEN v_att_wins THEN 'Victoire ! La Land n°' || d.target_idx || ' rejoint ton territoire, félicitations pour cette victoire.'
                               ELSE 'Victoire ! Tu gardes ta Land n°' || d.target_idx || ' et la Land n°' || d.stake_idx || ' de l''adversaire rejoint ta team, bravo ton territoire s''agrandit.' END;
      PERFORM _duel_notify(w.player_id, p_duel, 'victoire', v_txt);
    ELSE                                    -- camp perdant : la Land est perdue ; le capitaine peut encore éviter le burn
      v_txt := v_score || 'Défaite : la Land n°' || CASE WHEN v_att_wins THEN d.target_idx ELSE d.stake_idx END || ' passe chez l''adversaire. La prochaine fois il faudra faire plus d''efforts !'
            || CASE WHEN v_burn > 0 AND _is_captain_of(w.player_id, v_team) THEN ' Tu as ' || v_win || ' pour poser le Joker et éviter le burn de ' || v_burn || ' RPC (Joker : ' || _joker_price(v_team) || ' RPC ; les NYX des gagnants sont offerts par le jeu).'
                    WHEN v_burn > 0 THEN ' Ton capitaine peut encore poser un Joker pour éviter le burn.' ELSE '' END;
      PERFORM _duel_notify(w.player_id, p_duel, 'defaite', v_txt);
    END IF;
  END LOOP;
  IF NOT v_att_wins AND v_receiver IS NOT NULL AND NOT EXISTS (SELECT 1 FROM duel_members WHERE duel_id = p_duel AND player_id = v_receiver) THEN
    PERFORM _duel_notify(v_receiver, p_duel, 'victoire', 'Ta team a gagné un duel : la Land n°' || d.stake_idx || ' te revient !');
  END IF;
END $function$;

CREATE OR REPLACE FUNCTION public.tour_duel_won_lands()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'color', (SELECT color FROM teams WHERE id = _team_of(auth.uid())),
    'lands', COALESCE((SELECT jsonb_agg(DISTINCT x.land) FROM (
        SELECT CASE WHEN d.final_att > d.final_def THEN d.target_idx ELSE d.stake_idx END AS land
          FROM duels d
         WHERE auth.uid() IS NOT NULL AND d.lands_settled AND d.final_att IS NOT NULL
           AND _team_of(auth.uid()) = CASE WHEN d.final_att > d.final_def THEN d.attacker_team ELSE d.defender_team END
           AND (d.final_att > d.final_def OR d.receiver_id IS NOT NULL)) x
        JOIN tour_lands tl ON tl.idx = x.land
       WHERE tl.holder_id IS NOT NULL AND _team_of(tl.holder_id) = _team_of(auth.uid())), '[]'::jsonb)
              || COALESCE((SELECT jsonb_agg(idx) FROM tour_lands WHERE status = 'team' AND team_id = _team_of(auth.uid())), '[]'::jsonb)) $function$;

CREATE OR REPLACE FUNCTION public.tour_ghost_advance(p_player_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_ghost boolean; v_cur integer; v_start integer; v_seen timestamptz; v_debt integer; v_settle jsonb;
  v_stats jsonb; v_run record; v_steps integer; v_new integer; v_land tour_lands%ROWTYPE; v_owner uuid;
  v_amount integer; v_balance integer; v_moved integer := 0; v_lost numeric := 0; v_max timestamptz;
BEGIN
  SELECT tour_ghost, tour_idx, tour_start_idx, tour_run_seen_at, COALESCE(tour_debt_rpc,0), COALESCE(tour_ghost_stats,'{}'::jsonb)
    INTO v_ghost, v_cur, v_start, v_seen, v_debt, v_stats FROM players WHERE id = p_player_id FOR UPDATE;
  IF NOT COALESCE(v_ghost,false) OR v_cur IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_ghost'); END IF;
  v_seen := COALESCE(v_seen, now());

  IF v_debt > 0 THEN
    v_settle := _tour_settle_debt(p_player_id);
    IF NOT COALESCE((v_settle->>'settled')::boolean, false) THEN
      -- même règle que les autres RP : pion bloqué, les courses pendant la dette ne comptent pas pour le Tour
      SELECT COALESCE(SUM(distance),0), MAX(run_date) INTO v_lost, v_max FROM runs WHERE player_id = p_player_id AND run_date > v_seen;
      IF v_max IS NOT NULL THEN
        UPDATE players SET tour_run_seen_at = v_max,
          tour_ghost_stats = jsonb_set(v_stats,'{lost_km}', to_jsonb(COALESCE((v_stats->>'lost_km')::numeric,0) + v_lost)) WHERE id = p_player_id;
      END IF;
      RETURN jsonb_build_object('ok', true, 'blocked', true);
    END IF;
    v_stats := jsonb_set(jsonb_set(v_stats,'{paid}', to_jsonb(COALESCE((v_stats->>'paid')::int,0) + COALESCE((v_settle->>'paid')::int,0))),
                         '{tolls}', to_jsonb(COALESCE((v_stats->>'tolls')::int,0) + 1));
  END IF;

  FOR v_run IN SELECT id, distance, run_date FROM runs WHERE player_id = p_player_id AND run_date > v_seen ORDER BY run_date, id LOOP
    v_steps := GREATEST(1, ROUND(COALESCE(v_run.distance,0))::int);
    v_new := v_cur + v_steps;
    IF v_new - v_start >= 800 THEN  -- jamais de tour complet en mode auto (récompense réservée au joueur présent)
      UPDATE players SET tour_run_seen_at = v_run.run_date WHERE id = p_player_id;
      v_seen := v_run.run_date; CONTINUE;
    END IF;
    v_cur := v_new; v_seen := v_run.run_date; v_moved := v_moved + v_steps;
    v_stats := jsonb_set(v_stats,'{km}', to_jsonb(COALESCE((v_stats->>'km')::numeric,0) + COALESCE(v_run.distance,0)));
    SELECT * INTO v_land FROM tour_lands WHERE idx = (((v_cur % 800) + 800) % 800) FOR UPDATE;
    v_owner := CASE WHEN v_land.etape_owner_id IS NOT NULL THEN v_land.etape_owner_id
                    WHEN v_land.status IN ('rented','owned') THEN v_land.holder_id END;
    IF (v_owner IS NOT NULL AND v_owner <> p_player_id) OR (v_land.status = 'team' AND v_land.team_id IS DISTINCT FROM _team_of(p_player_id)) THEN
      v_amount := CASE WHEN v_land.status = 'team' THEN 800 ELSE tour_land_toll(v_land.etape_owner_id IS NOT NULL, v_land.stars, v_land.status = 'rented') END;
      SELECT rpc_balance INTO v_balance FROM players WHERE id = p_player_id;
      IF COALESCE(v_balance,0) >= v_amount THEN
        PERFORM _tour_collect_toll(p_player_id, v_land.idx, v_owner, v_amount);
        v_stats := jsonb_set(jsonb_set(v_stats,'{paid}', to_jsonb(COALESCE((v_stats->>'paid')::int,0) + v_amount)),
                             '{tolls}', to_jsonb(COALESCE((v_stats->>'tolls')::int,0) + 1));
      ELSE
        UPDATE players SET tour_debt_rpc = v_amount, tour_debt_kind = 'toll', tour_debt_idx = v_land.idx, tour_debt_owner = v_owner
          WHERE id = p_player_id AND COALESCE(tour_debt_rpc,0) = 0;
        EXIT;  -- pion arrêté sur la case ; les courses suivantes seront traitées comme « pendant la dette »
      END IF;
    END IF;
  END LOOP;

  UPDATE players SET tour_idx = v_cur, tour_run_seen_at = v_seen, tour_ghost_stats = v_stats WHERE id = p_player_id;
  RETURN jsonb_build_object('ok', true, 'moved', v_moved, 'idx', v_cur);
END $function$;

-- Les Lands déjà gagnées en duel et encore louées par un RP de la team gagnante passent à la team (les Lands achetées restent au RP).
WITH won AS (
  SELECT DISTINCT CASE WHEN d.final_att > d.final_def THEN d.target_idx ELSE d.stake_idx END AS land,
                  CASE WHEN d.final_att > d.final_def THEN d.attacker_team ELSE d.defender_team END AS team
    FROM duels d WHERE d.lands_settled AND d.final_att IS NOT NULL AND (d.final_att > d.final_def OR d.receiver_id IS NOT NULL))
UPDATE tour_lands l SET status = 'team', team_id = won.team, holder_id = NULL, lease_months = 0, free_months_left = 0, stars = 0,
       for_sale = false, sale_price = NULL, updated_at = now(),
       -- pas de 2e loyer si le RP a déjà payé ce mois-ci ; sinon la cagnotte le paie
       rented_at = CASE WHEN (SELECT tour_rent_last_charged_month FROM players WHERE id = l.holder_id) = to_char(now(), 'YYYY-MM') THEN now() ELSE l.rented_at END
  FROM won WHERE l.idx = won.land AND l.status = 'rented' AND _team_of(l.holder_id) = won.team AND NOT _land_locked(l.idx);

-- Une Land d'équipe n'a pas de détenteur : « holder_id <> moi » ne la protégeait pas (n'importe qui pouvait la libérer).
CREATE OR REPLACE FUNCTION public.tour_release_land(p_player_id uuid, p_idx integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_land tour_lands%ROWTYPE;
BEGIN
  
  IF auth.uid() IS DISTINCT FROM p_player_id THEN RETURN jsonb_build_object('ok', false, 'error', 'forbidden'); END IF;
SELECT * INTO v_land FROM tour_lands WHERE idx=p_idx FOR UPDATE;
  IF v_land IS NULL THEN RETURN jsonb_build_object('ok',false,'error','invalid_land'); END IF;
  IF _land_locked(p_idx) THEN RETURN jsonb_build_object('ok',false,'error','land_en_duel'); END IF;
  IF v_land.type='etape' THEN
    IF v_land.etape_owner_id IS DISTINCT FROM p_player_id THEN RETURN jsonb_build_object('ok',false,'error','not_owner'); END IF;
    UPDATE tour_lands SET etape_owner_id=null, stars=0, updated_at=now() WHERE idx=p_idx;
  ELSE
    IF v_land.holder_id IS DISTINCT FROM p_player_id THEN RETURN jsonb_build_object('ok',false,'error','not_owner'); END IF;
    UPDATE tour_lands SET status='free', holder_id=null, stars=0, lease_months=0, free_months_left=0, for_sale=false, sale_price=null, updated_at=now() WHERE idx=p_idx;
  END IF;
  RETURN jsonb_build_object('ok',true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.tour_unlist_for_sale(p_player_id uuid, p_idx integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_land tour_lands%ROWTYPE;
BEGIN
  
  IF auth.uid() IS DISTINCT FROM p_player_id THEN RETURN jsonb_build_object('ok', false, 'error', 'forbidden'); END IF;
SELECT * INTO v_land FROM tour_lands WHERE idx=p_idx FOR UPDATE;
  IF v_land IS NULL THEN RETURN jsonb_build_object('ok',false,'error','invalid_land'); END IF;
  IF (v_land.type='etape' AND v_land.etape_owner_id IS DISTINCT FROM p_player_id) OR (v_land.type<>'etape' AND v_land.holder_id IS DISTINCT FROM p_player_id) THEN
    RETURN jsonb_build_object('ok',false,'error','not_owner');
  END IF;
  UPDATE tour_lands SET for_sale=false, sale_price=null, updated_at=now() WHERE idx=p_idx;
  RETURN jsonb_build_object('ok',true);
END;
$function$;

-- Team supprimée : ses Lands d'équipe redeviennent libres (sinon la suppression de la team échoue).
CREATE OR REPLACE FUNCTION public._team_lands_release()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE tour_lands SET status = 'free', team_id = NULL, holder_id = NULL, lease_months = 0, updated_at = now() WHERE team_id = OLD.id;
  RETURN OLD;
END $function$;
DROP TRIGGER IF EXISTS team_lands_release ON teams;
CREATE TRIGGER team_lands_release BEFORE DELETE ON teams FOR EACH ROW EXECUTE FUNCTION _team_lands_release();

-- L'ancien « + » (location au nom du RP) est remplacé par tour_team_upgrade : une vieille version de l'appli ne doit plus l'utiliser.
REVOKE EXECUTE ON FUNCTION public.tour_upgrade_land(boolean) FROM public, anon, authenticated;

-- Le capitaine libère une Land de team (elle redevient libre ; le loyer du mois déjà payé n'est pas rendu)
CREATE OR REPLACE FUNCTION public.tour_team_release_land(p_idx integer)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); l tour_lands%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_logged_in'); END IF;
  SELECT * INTO l FROM tour_lands WHERE idx = p_idx FOR UPDATE;
  IF NOT FOUND OR l.status <> 'team' THEN RETURN jsonb_build_object('ok', false, 'error', 'not_team_land'); END IF;
  IF l.team_id IS DISTINCT FROM _team_of(v_uid) OR NOT COALESCE(_is_captain_of(v_uid, l.team_id), false) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF _land_locked(p_idx) THEN RETURN jsonb_build_object('ok', false, 'error', 'land_deja_en_duel'); END IF;
  UPDATE tour_lands SET status = 'free', team_id = NULL, holder_id = NULL, stars = 0, lease_months = 0, free_months_left = 0,
         rented_at = NULL, for_sale = false, sale_price = NULL, updated_at = now() WHERE idx = p_idx;
  RETURN jsonb_build_object('ok', true);
END $function$;
REVOKE ALL ON FUNCTION public.tour_team_release_land(integer) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.tour_team_release_land(integer) TO authenticated;
