-- 02/12/2026 : le capitaine peut retirer d'un duel un renfort (helper) qui n'a marqué AUCUN point.
-- Jamais le lanceur ni l'attaqué (holder). Libère la place et le RP.
CREATE OR REPLACE FUNCTION public.duel_captain_remove(p_duel bigint, p_player uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_uid uuid := auth.uid(); d duels%ROWTYPE; m duel_members%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT _duels_enabled_for(v_uid) THEN RETURN jsonb_build_object('ok', false, 'error', 'duels_off'); END IF;
  SELECT * INTO d FROM duels WHERE id = p_duel FOR UPDATE;
  IF NOT FOUND OR d.status <> 'active' THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_en_duel'); END IF;
  IF now() >= d.end_at THEN RETURN jsonb_build_object('ok', false, 'error', 'duel_termine'); END IF;
  SELECT * INTO m FROM duel_members WHERE duel_id = p_duel AND player_id = p_player;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_en_duel'); END IF;
  IF NOT _is_captain_of(v_uid, _team_of(p_player)) THEN RETURN jsonb_build_object('ok', false, 'error', 'pas_capitaine'); END IF;
  IF m.role <> 'helper' THEN RETURN jsonb_build_object('ok', false, 'error', 'ne_peut_pas_retirer'); END IF;
  IF _duel_member_pts(p_duel, p_player) > 0 THEN RETURN jsonb_build_object('ok', false, 'error', 'rp_a_des_points'); END IF;
  DELETE FROM duel_members WHERE duel_id = p_duel AND player_id = p_player;
  PERFORM _duel_notify(p_player, p_duel, 'info', 'Ton capitaine t''a retiré du duel (aucun point marqué). Tu peux rejoindre un autre duel.');
  RETURN jsonb_build_object('ok', true);
END $function$;
GRANT EXECUTE ON FUNCTION public.duel_captain_remove(bigint, uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.duel_captain_remove(bigint, uuid) FROM anon, public;
