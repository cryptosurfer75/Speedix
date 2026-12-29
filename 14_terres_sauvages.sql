-- SPEEDIX — TERRES SAUVAGES (décidé le 29/12/2026). NON APPLIQUÉ, NON TESTÉ. À passer APRÈS 13_lands_equipe_plus.sql.
-- Locations des RP sans team ou en Team Open : duel en tête à tête, 72 h de points, sans renfort, carte, Joker ni burn.
-- Le vainqueur prend la Land en jeu ; s'il est dans une team privée, elle va à la team.

ALTER TABLE duels ADD COLUMN IF NOT EXISTS wild boolean NOT NULL DEFAULT false;
ALTER TABLE duels ALTER COLUMN attacker_team DROP NOT NULL;
ALTER TABLE duels ALTER COLUMN defender_team DROP NOT NULL;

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

CREATE OR REPLACE FUNCTION public.duel_join(p_duel bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); d duels%ROWTYPE; v_team uuid; v_side text; v_n int; m record; v_name text;
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'duels_off'); END IF;
  SELECT * INTO d FROM duels WHERE id = p_duel FOR UPDATE;
  IF NOT FOUND OR d.status <> 'active' THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_introuvable'); END IF;
  IF d.wild THEN RETURN jsonb_build_object('ok', false, 'error', 'tete_a_tete'); END IF;
  SELECT COALESCE(username, 'Un RP') INTO v_name FROM players WHERE id = v_uid;
  IF now() >= d.end_at THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_termine'); END IF;
  IF _duel_of_player(v_uid) IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'deja_engage'); END IF;
  v_team := _team_of(v_uid);
  v_side := CASE WHEN v_team = d.attacker_team THEN 'att' WHEN v_team = d.defender_team THEN 'def' ELSE NULL END;
  IF v_side IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_de_ta_team'); END IF;
  SELECT count(*) INTO v_n FROM duel_members WHERE duel_id = p_duel AND side = v_side;
  IF v_n >= _duel_side_cap(p_duel, v_side, v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', CASE WHEN v_n >= 3 THEN 'camp_complet_premium' ELSE 'camp_complet' END); END IF;
  INSERT INTO duel_members (duel_id, player_id, side, role) VALUES (p_duel, v_uid, v_side, 'helper');
  FOR m IN SELECT player_id, side FROM duel_members WHERE duel_id = p_duel AND player_id <> v_uid LOOP
    PERFORM _duel_notify(m.player_id, p_duel, 'info', CASE WHEN m.side = v_side THEN v_name || ' te rejoint dans le duel !' ELSE v_name || ' rejoint le duel adverse.' END);
  END LOOP;
  RETURN jsonb_build_object('ok', true);
END $function$;

CREATE OR REPLACE FUNCTION public.duel_play_card(p_card bigint, p_target uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); c duel_cards%ROWTYPE; d duels%ROWTYPE; v_duel bigint; v_side text; v_foe text; v_until timestamptz; v_bonus int; v_name text; v_txt text; m record;
BEGIN
  IF v_uid IS NULL OR NOT _duel_cards_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'cartes_off'); END IF;
  SELECT * INTO c FROM duel_cards WHERE id = p_card AND player_id = v_uid AND used_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'carte_introuvable'); END IF;
  v_duel := _duel_of_player(v_uid);
  IF v_duel IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_en_duel'); END IF;
  SELECT * INTO d FROM duels WHERE id = v_duel FOR UPDATE;
  IF d.wild THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_de_carte'); END IF;
  IF d.status <> 'active' OR now() >= d.end_at THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_termine'); END IF;
  IF EXISTS (SELECT 1 FROM duel_card_plays WHERE duel_id = v_duel AND card = 'prison' AND target_id = v_uid AND until > now()) THEN RETURN jsonb_build_object('ok', false, 'error', 'prisonnier_bloque'); END IF;   -- 02/12/2026 : Prison bloque toutes les actions du RP visé pendant 24 h (le Joker du capitaine reste jouable)
  SELECT side INTO v_side FROM duel_members WHERE duel_id = v_duel AND player_id = v_uid;
  v_foe := CASE WHEN v_side = 'att' THEN 'def' ELSE 'att' END;
  IF EXISTS (SELECT 1 FROM duel_card_plays WHERE duel_id = v_duel AND player_id = v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'carte_deja_jouee_par_toi'); END IF;
  IF EXISTS (SELECT 1 FROM duel_card_plays WHERE duel_id = v_duel AND side = v_side AND card = c.card) THEN RETURN jsonb_build_object('ok', false, 'error', 'carte_deja_jouee_equipe'); END IF;
  SELECT COALESCE(username, 'Un RP') INTO v_name FROM players WHERE id = v_uid;

  IF c.card = 'chronos' THEN
    IF EXISTS (SELECT 1 FROM duel_card_plays WHERE duel_id = v_duel AND card = 'chronos') THEN RETURN jsonb_build_object('ok', false, 'error', 'chronos_deja_jouee'); END IF;
    UPDATE duels SET end_at = end_at + interval '24 hours', resolve_at = resolve_at + interval '24 hours',
                     reminded = (end_at + interval '24 hours' - interval '24 hours' <= now()) WHERE id = v_duel;   -- le rappel « 24 h restantes » repart si le duel dure de nouveau plus de 24 h
    v_txt := v_name || ' a joué CHRONOS : le duel est prolongé de 24 h.';
  ELSIF c.card = 'flash' THEN
    IF now() >= d.launched_at + interval '24 hours' THEN RETURN jsonb_build_object('ok', false, 'error', 'flash_hors_delai'); END IF;
    v_bonus := 400;
    v_txt := v_name || ' a joué FLASH : +400 points pour son équipe.';
  ELSIF c.card = 'power' THEN
    v_txt := v_name || ' a joué POWER : ses prochains points comptent double.';
  ELSIF c.card = 'help' THEN
    v_txt := v_name || ' a joué HELP : un coéquipier de plus peut rejoindre le duel.';
  ELSIF c.card = 'prison' THEN
    IF p_target IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'cible_requise'); END IF;
    IF NOT EXISTS (SELECT 1 FROM duel_members WHERE duel_id = v_duel AND player_id = p_target AND side = v_foe) THEN RETURN jsonb_build_object('ok', false, 'error', 'cible_invalide'); END IF;
    IF (SELECT count(*) FROM duel_members WHERE duel_id = v_duel AND side = v_foe) < 2 THEN RETURN jsonb_build_object('ok', false, 'error', 'cible_seule'); END IF;
    -- 02/12/2026 : un RP qui a joué POWER dans ce duel est protégé de Prison (sinon trop facile, comme Gel sur Boost)
    IF EXISTS (SELECT 1 FROM duel_card_plays WHERE duel_id = v_duel AND player_id = p_target AND card = 'power') THEN RETURN jsonb_build_object('ok', false, 'error', 'cible_protegee_power'); END IF;
    -- 12/12/2026 : Prison une fois sur deux — un RP mis en prison dans son duel précédent est protégé dans celui-ci
    IF _duel_prison_protected(v_duel, p_target) THEN RETURN jsonb_build_object('ok', false, 'error', 'cible_protegee_prison'); END IF;
    v_until := now() + interval '24 hours';
    v_txt := v_name || ' a joué PRISON : ' || COALESCE((SELECT username FROM players WHERE id = p_target), 'un RP') || ' est bloqué pendant 24 h.';
  END IF;

  INSERT INTO duel_card_plays (duel_id, card, player_id, side, target_id, until, bonus_pts) VALUES (v_duel, c.card, v_uid, v_side, CASE WHEN c.card = 'prison' THEN p_target END, v_until, v_bonus);
  UPDATE duel_cards SET used_at = now(), used_duel = v_duel WHERE id = p_card;
  FOR m IN SELECT player_id FROM duel_members WHERE duel_id = v_duel AND player_id <> v_uid LOOP PERFORM _duel_notify(m.player_id, v_duel, 'info', v_txt); END LOOP;
  RETURN jsonb_build_object('ok', true, 'card', c.card);
END $function$;

CREATE OR REPLACE FUNCTION public.duel_play_joker(p_duel bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); d duels%ROWTYPE; v_team uuid; v_price int; m record;
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'duels_off'); END IF;
  SELECT * INTO d FROM duels WHERE id = p_duel FOR UPDATE;
  IF NOT FOUND OR d.status <> 'active' THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_termine'); END IF;
  IF d.wild THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_de_joker'); END IF;
  v_team := _team_of(v_uid);
  IF v_team IS DISTINCT FROM d.attacker_team AND v_team IS DISTINCT FROM d.defender_team THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_ta_team'); END IF;
  IF NOT _is_captain_of(v_uid, v_team) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF d.joker_team IS NOT NULL AND d.joker_team = v_team THEN RETURN jsonb_build_object('ok', false, 'error', 'joker_deja_joue'); END IF;
  IF now() < d.end_at OR now() >= d.resolve_at THEN RETURN jsonb_build_object('ok', false, 'error', 'joker_pas_encore'); END IF;
  -- seul le camp qui paierait un burn peut jouer le Joker (jamais le gagnant, ni en cas d'égalité)
  IF (_duel_loss(p_duel)->>'loser_team')::uuid IS DISTINCT FROM v_team OR (_duel_loss(p_duel)->>'delta')::int = 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'rien_a_eviter'); END IF;
  v_price := _joker_price(v_team);
  IF _team_pot(v_team) < v_price THEN RETURN jsonb_build_object('ok', false, 'error', 'cagnotte_insuffisante', 'price', v_price, 'pot', _team_pot(v_team)); END IF;
  PERFORM _team_pot_add(v_team, -v_price, 'Joker', p_duel);
  UPDATE duels SET joker_team = v_team, joker_price = v_price, joker_by = v_uid, joker_at = now() WHERE id = p_duel;
  FOR m IN SELECT player_id FROM duel_members WHERE duel_id = p_duel AND side = CASE WHEN v_team = d.attacker_team THEN 'att' ELSE 'def' END LOOP
    PERFORM _duel_notify(m.player_id, p_duel, 'info', 'Ton capitaine a joué le Joker. Le burn a été évité de justesse.');
  END LOOP;
  PERFORM _duel_resolve(p_duel);
  RETURN jsonb_build_object('ok', true, 'price', v_price);
END $function$;

CREATE OR REPLACE FUNCTION public._duel_loss(p_duel bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE d duels%ROWTYPE; a int; f int; v_delta int; v_loser uuid; v_raw bigint; v_cap bigint; v_joker boolean;
BEGIN
  SELECT * INTO d FROM duels WHERE id = p_duel;
  IF d.final_att IS NOT NULL THEN a := d.final_att; f := d.final_def;   -- scores figés à la fin des 72 h
  ELSE a := _duel_side_pts(p_duel, 'att'); f := _duel_side_pts(p_duel, 'def'); END IF;
  v_delta := abs(a - f);
  IF d.wild THEN RETURN jsonb_build_object('att', a, 'def', f, 'delta', v_delta, 'loser_team', NULL, 'raw', 0, 'cap', 0, 'paid', 0, 'joker', false); END IF;
  v_loser := CASE WHEN a > f THEN d.defender_team ELSE d.attacker_team END;  -- égalité : le défenseur gagne
  v_raw := v_delta::bigint * 20;
  v_cap := floor(_team_pot(v_loser) * 0.15);
  v_joker := d.joker_team IS NOT DISTINCT FROM v_loser AND d.joker_team IS NOT NULL;
  RETURN jsonb_build_object('att', a, 'def', f, 'delta', v_delta, 'loser_team', v_loser, 'raw', v_raw, 'cap', v_cap,
                            'paid', CASE WHEN v_joker THEN 0 ELSE LEAST(v_raw, v_cap) END, 'joker', v_joker);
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
  IF v_att_wins THEN
    UPDATE tour_lands SET holder_id = d.launcher_id, status = 'rented', rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
           for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = d.target_idx;
  ELSE
    IF _can_hold_more(d.holder_id) THEN v_receiver := d.holder_id;
    ELSE
      SELECT tm.player_id INTO v_receiver FROM team_members tm JOIN players p ON p.id = tm.player_id
       WHERE _team_of(tm.player_id) = d.defender_team AND COALESCE(p.premium, false) AND NOT COALESCE(p.is_bot, false) AND tm.player_id <> d.holder_id
       ORDER BY (SELECT count(*) FROM tour_lands x WHERE x.holder_id = tm.player_id AND x.status = 'rented'), tm.player_id LIMIT 1;
    END IF;
    IF v_receiver IS NOT NULL THEN
      UPDATE tour_lands SET holder_id = v_receiver, status = 'rented', rented_at = now(), lease_months = 0, free_months_left = 0, stars = 0,
             for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = d.stake_idx;
    ELSE
      UPDATE tour_lands SET holder_id = NULL, status = 'free', lease_months = 0, free_months_left = 0, stars = 0,
             for_sale = false, sale_price = NULL, visits = 0, earned = 0, updated_at = now() WHERE idx = d.stake_idx;
    END IF;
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

CREATE OR REPLACE FUNCTION public._duel_resolve(p_duel bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  d duels%ROWTYPE; v_loss jsonb; v_att int; v_def int; v_attack_wins boolean; v_delta int; v_pen bigint; v_loser uuid;
  v_nyx int; v_gains jsonb := '[]'::jsonb; w record;
BEGIN
  SELECT * INTO d FROM duels WHERE id = p_duel FOR UPDATE;
  IF NOT FOUND OR d.status <> 'active' THEN RETURN NULL; END IF;
  IF d.wild THEN   -- ni burn, ni Joker, ni NYX
    IF NOT d.lands_settled THEN PERFORM _duel_settle_lands(p_duel); SELECT * INTO d FROM duels WHERE id = p_duel; END IF;
    UPDATE duels SET status = 'done', resolved_at = now(), result = jsonb_build_object('winner', CASE WHEN d.forced_draw THEN 'draw' WHEN d.final_att > d.final_def THEN 'attackers' ELSE 'defenders' END,
             'att', d.final_att, 'def', d.final_def, 'delta', abs(d.final_att - d.final_def), 'penalty', jsonb_build_object('delta', 0, 'paid', 0), 'nyx', '[]'::jsonb, 'receiver', d.receiver_id) WHERE id = p_duel;
    RETURN (SELECT result FROM duels WHERE id = p_duel);
  END IF;
  IF d.forced_draw THEN   -- MATCH NUL décidé à la main : ni gagnant ni perdant, aucune Land ne bouge, pas de burn ni de Joker
    IF NOT d.lands_settled THEN PERFORM _duel_settle_lands(p_duel); SELECT * INTO d FROM duels WHERE id = p_duel; END IF;
    UPDATE duels SET status = 'done', resolved_at = now(), end_at = LEAST(end_at, now()), resolve_at = now(),
           result = jsonb_build_object('winner', 'draw', 'att', d.final_att, 'def', d.final_def, 'delta', 0, 'penalty', jsonb_build_object('delta', 0, 'paid', 0), 'nyx', '[]'::jsonb)
     WHERE id = p_duel;
    RETURN (SELECT result FROM duels WHERE id = p_duel);
  END IF;
  IF NOT d.lands_settled THEN PERFORM _duel_settle_lands(p_duel); SELECT * INTO d FROM duels WHERE id = p_duel; END IF;
  v_loss := _duel_loss(p_duel);
  v_att := (v_loss->>'att')::int; v_def := (v_loss->>'def')::int; v_delta := (v_loss->>'delta')::int;
  v_attack_wins := v_att > v_def; v_loser := (v_loss->>'loser_team')::uuid; v_pen := (v_loss->>'paid')::bigint;

  -- burn sur la cagnotte de la team perdante (0 si Joker ; égalité : écart 0)
  IF v_pen > 0 THEN
    PERFORM _team_pot_add(v_loser, -v_pen, 'Burn de défaite', p_duel);
    FOR w IN SELECT player_id FROM duel_members WHERE duel_id = p_duel AND side = CASE WHEN v_loser = d.attacker_team THEN 'att' ELSE 'def' END LOOP
      PERFORM _duel_notify(w.player_id, p_duel, 'info', 'Le burn de ' || v_pen || ' RPC a été prélevé sur la cagnotte de ta team.');
    END LOOP;
  END IF;

  -- Joker du perdant : NYX aux gagnants (3 max, ≥ 300 pts dans le duel) = 5 mini, +1 par 500 pts d'écart au-delà de 500, 10 maxi
  IF (v_loss->>'joker')::boolean AND v_delta > 0 THEN
    v_nyx := LEAST(10, 5 + GREATEST(0, floor((v_delta - 500) / 500.0)::int));
    FOR w IN SELECT m.player_id FROM duel_members m
              WHERE m.duel_id = p_duel AND m.side = CASE WHEN v_attack_wins THEN 'att' ELSE 'def' END
                AND _duel_member_pts(p_duel, m.player_id) >= 300 LOOP
      PERFORM credit_player(w.player_id, 0, v_nyx, 'Duel : Joker adverse');
      v_gains := v_gains || jsonb_build_object('player', w.player_id, 'nyx', v_nyx);
      PERFORM _duel_notify(w.player_id, p_duel, 'victoire', 'Joker de l''adversaire : +' || v_nyx || ' NYX pour ta participation à ce duel.');
    END LOOP;
  END IF;

  UPDATE duels SET status = 'done', resolved_at = now(),
         result = jsonb_build_object('winner', CASE WHEN v_attack_wins THEN 'attackers' ELSE 'defenders' END, 'att', v_att, 'def', v_def, 'delta', v_delta,
                                     'penalty', v_loss, 'nyx', v_gains, 'receiver', d.receiver_id)
   WHERE id = p_duel;
  RETURN (SELECT result FROM duels WHERE id = p_duel);
END $function$;

CREATE OR REPLACE FUNCTION public.duel_tick()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE d duels%ROWTYPE; m record; v_txt text; v_resolved int := 0;
BEGIN
  IF _duels_mode() = 'off' THEN RETURN jsonb_build_object('skipped', 'off'); END IF;
  FOR d IN SELECT * FROM duels WHERE status = 'active' AND NOT reminded AND NOT wild AND end_at - interval '24 hours' <= now() LOOP
    v_txt := 'Il reste 24 h sur ton duel ! ' || (SELECT name FROM teams WHERE id = d.attacker_team) || ' ' || _duel_side_pts(d.id, 'att') || ' – ' || _duel_side_pts(d.id, 'def') || ' ' || (SELECT name FROM teams WHERE id = d.defender_team) || '.';
    FOR m IN SELECT player_id FROM duel_members WHERE duel_id = d.id LOOP PERFORM _duel_notify(m.player_id, d.id, 'info', v_txt); END LOOP;
    UPDATE duels SET reminded = true WHERE id = d.id;
  END LOOP;
  FOR d IN SELECT * FROM duels WHERE status = 'active' AND NOT lands_settled AND end_at <= now() LOOP
    PERFORM _duel_settle_lands(d.id);
  END LOOP;
  FOR d IN SELECT * FROM duels WHERE status = 'active' AND resolve_at <= now() ORDER BY resolve_at LOOP
    PERFORM _duel_resolve(d.id); v_resolved := v_resolved + 1;
  END LOOP;
  RETURN jsonb_build_object('resolved', v_resolved);
END $function$;

CREATE OR REPLACE FUNCTION public._duel_cards_on_done()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_win uuid; m record; v_parts int;
BEGIN
  IF NOT _duel_cards_enabled() OR NEW.wild THEN RETURN NEW; END IF;
  IF NEW.result->>'winner' = 'draw' THEN RETURN NEW; END IF;   -- match nul : ni roue de victoire ni participation
  IF NEW.status <> 'done' OR OLD.status IS NOT DISTINCT FROM 'done' THEN RETURN NEW; END IF;
  BEGIN
    -- roue du vainqueur : le RP attaquant (🗡️) ou le RP défenseur (🛡️) selon le camp gagnant
    v_win := CASE WHEN NEW.result->>'winner' = 'attackers' THEN NEW.launcher_id ELSE NEW.holder_id END;
    IF v_win IS NOT NULL THEN PERFORM _duel_grant_spin(v_win, 'duel_win', NEW.id); END IF;
    -- participations : 1 part pour chaque COÉQUIPIER (role 'helper') ACTIF (≥ 100 pts, gagnant OU perdant) ; 3 parts = 1 tour de roue
    -- une participation ne compte que si le RP a marqué au moins 100 pts dans ce duel (anti « j'entre à 5 min de la fin ») ; seuil réglable
    FOR m IN SELECT dm.player_id FROM duel_members dm JOIN players p ON p.id = dm.player_id
              WHERE dm.duel_id = NEW.id AND NOT COALESCE(p.is_bot, false)
                -- coéquipiers : toujours ; RP attaqué (holder) : seulement s'il PERD (sinon il a déjà la roue de victoire) ; RP qui lance : jamais (roue de victoire, sinon 2 tours)
                AND (dm.role = 'helper' OR (dm.role = 'holder' AND NEW.result->>'winner' = 'attackers'))
                AND _duel_cards_enabled_for(dm.player_id) AND _duel_member_pts(NEW.id, dm.player_id) >= COALESCE((SELECT value::int FROM game_settings WHERE key = 'duel_participation_min_pts'), 100) LOOP
      INSERT INTO duel_fragments (player_id, parts) VALUES (m.player_id, 1)
        ON CONFLICT (player_id) DO UPDATE SET parts = duel_fragments.parts + 1 RETURNING parts INTO v_parts;
      IF v_parts >= 3 THEN
        UPDATE duel_fragments SET parts = 0 WHERE player_id = m.player_id;
        PERFORM _duel_grant_spin(m.player_id, 'camembert', NEW.id);
      END IF;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    NULL;   -- une panne des cartes ne doit JAMAIS empêcher un duel de se terminer
  END;
  RETURN NEW;
END $function$;

CREATE OR REPLACE FUNCTION public.duel_my_state()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); v_team uuid; v_out jsonb;
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('enabled', false); END IF;
  v_team := _team_of(v_uid);
  SELECT jsonb_build_object(
    'enabled', true, 'now', now(), 'period_start', (SELECT value FROM game_settings WHERE key = 'period_start'), 'team_id', v_team, 'pot', _team_pot(v_team), 'joker_price', CASE WHEN v_team IS NULL THEN NULL ELSE _joker_price(v_team) END,
    'is_captain', v_team IS NOT NULL AND _is_captain_of(v_uid, v_team),
    'duels', COALESCE((SELECT jsonb_agg(x ORDER BY x->>'launched_at' DESC) FROM (
        SELECT jsonb_build_object('id', d.id, 'wild', d.wild, 'status', d.status, 'attacker_team', d.attacker_team, 'defender_team', d.defender_team,
          'stake_idx', d.stake_idx, 'target_idx', d.target_idx, 'launched_at', d.launched_at, 'end_at', d.end_at, 'resolve_at', d.resolve_at,
          'joker_team', d.joker_team, 'joker_price', d.joker_price, 'result', d.result,
          'loss', CASE WHEN d.status = 'active' THEN _duel_loss(d.id) END,
          'plays', (SELECT COALESCE(jsonb_agg(jsonb_build_object('card', cp.card, 'player_id', cp.player_id, 'target', cp.target_id, 'until', cp.until, 'at', cp.played_at,
                      'value', CASE cp.card WHEN 'flash' THEN cp.bonus_pts WHEN 'power' THEN _duel_power_bonus(d.id, cp.player_id) END) ORDER BY cp.id), '[]'::jsonb) FROM duel_card_plays cp WHERE cp.duel_id = d.id),
          'members', (SELECT jsonb_agg(jsonb_build_object('player_id', m.player_id, 'username', p.username, 'side', m.side, 'role', m.role,
                                                            'pts', _duel_member_pts(d.id, m.player_id), 'premium', COALESCE(p.premium, false), 'prison_protected', _duel_prison_protected(d.id, m.player_id)) ORDER BY (m.role = 'helper'), m.joined_at) FROM duel_members m JOIN players p ON p.id = m.player_id WHERE m.duel_id = d.id)) x
          FROM duels d
         WHERE d.status = 'active' OR (d.status = 'done' AND (d.attacker_team = v_team OR d.defender_team = v_team
                OR EXISTS (SELECT 1 FROM duel_members me WHERE me.duel_id = d.id AND me.player_id = v_uid)
                OR d.resolved_at >= (SELECT value FROM game_settings WHERE key = 'period_start')::timestamptz))
      ) q), '[]'::jsonb)
  ) INTO v_out;
  RETURN v_out;
END $function$;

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
    'wild', (SELECT count(*) FROM tour_lands l WHERE l.type <> 'etape' AND l.status = 'rented' AND l.holder_id IS NOT NULL AND (_team_of(l.holder_id) IS NULL OR _team_is_open(_team_of(l.holder_id)))),
    'teams', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'color', t.color, 'blason_index', t.blason_index,
                         'n', c.n, 'own', c.own, 'etapes', c.etapes, 'loc', c.loc,
                         -- duels terminés gagnés / perdus par la team (vainqueur = résultat du combat ; le Joker n'y change rien)
                         'wins',   (SELECT count(*) FROM duels d WHERE d.status = 'done' AND ((d.attacker_team = t.id AND d.result->>'winner' = 'attackers') OR (d.defender_team = t.id AND d.result->>'winner' = 'defenders'))),
                         'losses', (SELECT count(*) FROM duels d WHERE d.status = 'done' AND ((d.attacker_team = t.id AND d.result->>'winner' = 'defenders') OR (d.defender_team = t.id AND d.result->>'winner' = 'attackers'))),
                         -- Lands gagnées en duel que la team détient ENCORE (case hachurée sur la carte, sans limite de durée)
                         'won', (SELECT count(DISTINCT x.land) FROM (SELECT CASE WHEN dd.final_att > dd.final_def THEN dd.target_idx ELSE dd.stake_idx END AS land
                                   FROM duels dd WHERE dd.lands_settled AND dd.final_att IS NOT NULL AND (dd.final_att > dd.final_def OR dd.receiver_id IS NOT NULL)
                                    AND CASE WHEN dd.final_att > dd.final_def THEN dd.attacker_team ELSE dd.defender_team END = t.id) x
                                   JOIN tour_lands tl ON tl.idx = x.land WHERE tl.holder_id IS NOT NULL AND _team_of(tl.holder_id) = t.id)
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
