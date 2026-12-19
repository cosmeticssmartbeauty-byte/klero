BEGIN;

ALTER TABLE public.quota_reservations
ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
ADD COLUMN IF NOT EXISTS reservation_purpose TEXT NOT NULL DEFAULT 'operation'
    CHECK (reservation_purpose IN ('operation', 'draft')),
ADD COLUMN IF NOT EXISTS expires_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.release_quota(
    p_user_id UUID,
    p_action TEXT,
    p_plan TEXT,
    p_period DATE,
    p_reservation_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_period DATE;
    v_legacy_period DATE;
BEGIN
    IF p_action IS NULL
       OR p_action NOT IN ('analysis', 'docx')
       OR p_plan IS NULL
       OR p_plan NOT IN (
           'free', 'standard', 'enterprise', 'legacy_credit',
           'legacy_lifetime', 'legacy_unlimited'
       )
       OR (p_plan NOT IN ('enterprise', 'legacy_unlimited')
           AND p_reservation_id IS NULL) THEN
        RETURN jsonb_build_object('released', FALSE);
    END IF;

    IF p_plan IN ('enterprise', 'legacy_unlimited') THEN
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    SELECT free_monthly_period_start, (usage_reset_at AT TIME ZONE 'UTC')::DATE
    INTO v_period, v_legacy_period
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('released', FALSE);
    END IF;

    UPDATE public.quota_reservations
    SET released_at = NOW()
    WHERE id = p_reservation_id
      AND user_id = p_user_id
      AND action = p_action
      AND plan = p_plan
      AND period = p_period
      AND released_at IS NULL
      AND completed_at IS NULL;

    IF NOT FOUND THEN
        PERFORM 1
        FROM public.quota_reservations
        WHERE id = p_reservation_id AND user_id = p_user_id
          AND action = p_action AND plan = p_plan AND period = p_period
          AND released_at IS NOT NULL;
        IF NOT FOUND THEN
            RETURN jsonb_build_object('released', FALSE);
        END IF;
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    IF p_plan = 'legacy_credit' THEN
        UPDATE public.user_profiles
        SET paid_credits = paid_credits + 1
        WHERE id = p_user_id;
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    IF p_plan = 'free' AND p_action = 'docx' THEN
        UPDATE public.stripe_docx_purchases
        SET used_reservation_id = NULL
        WHERE user_id = p_user_id AND refund_tracking_ready
          AND used_reservation_id = p_reservation_id;
        UPDATE public.revenuecat_docx_purchases
        SET used_reservation_id = NULL
        WHERE user_id = p_user_id AND used_reservation_id = p_reservation_id;
        UPDATE public.user_profiles
        SET docx_credits = docx_credits + 1
        WHERE id = p_user_id;
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    IF p_plan = 'legacy_lifetime' THEN
        IF p_action <> 'analysis' THEN
            RETURN jsonb_build_object('released', FALSE);
        END IF;
        IF v_legacy_period = p_period THEN
            UPDATE public.user_profiles
            SET monthly_usage_count = GREATEST(monthly_usage_count - 1, 0)
            WHERE id = p_user_id;
        END IF;
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    IF v_period IS DISTINCT FROM p_period THEN
        RETURN jsonb_build_object('released', TRUE);
    END IF;

    IF p_plan = 'standard' THEN
        IF p_action = 'analysis' THEN
            UPDATE public.user_profiles
            SET standard_monthly_analysis_count =
                GREATEST(standard_monthly_analysis_count - 1, 0)
            WHERE id = p_user_id;
        ELSE
            UPDATE public.user_profiles
            SET monthly_docx_download_count =
                GREATEST(monthly_docx_download_count - 1, 0)
            WHERE id = p_user_id;
        END IF;
    ELSIF p_action = 'analysis' THEN
        UPDATE public.user_profiles
        SET free_monthly_analyses_used =
            GREATEST(free_monthly_analyses_used - 1, 0)
        WHERE id = p_user_id;
    END IF;

    RETURN jsonb_build_object('released', TRUE);
END;
$function$;

CREATE OR REPLACE FUNCTION public.release_expired_docx_draft_reservations(
    p_user_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_reservation RECORD;
    v_release_result JSONB;
    v_released_count INTEGER := 0;
BEGIN
    PERFORM 1
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 0;
    END IF;

    FOR v_reservation IN
        SELECT id, plan, period
        FROM public.quota_reservations
        WHERE user_id = p_user_id
          AND action = 'docx'
          AND reservation_purpose = 'draft'
          AND expires_at <= NOW()
          AND released_at IS NULL
          AND completed_at IS NULL
        FOR UPDATE
    LOOP
        v_release_result := public.release_quota(
            p_user_id,
            'docx',
            v_reservation.plan,
            v_reservation.period,
            v_reservation.id
        );
        IF v_release_result->>'released' IS DISTINCT FROM 'true' THEN
            RAISE EXCEPTION 'Could not release expired DOCX draft reservation';
        END IF;
        v_released_count := v_released_count + 1;
    END LOOP;

    RETURN v_released_count;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reserve_docx_draft(
    p_user_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_result JSONB;
    v_reservation_id UUID;
    v_expires_at TIMESTAMPTZ;
BEGIN
    PERFORM public.release_expired_docx_draft_reservations(p_user_id);
    v_result := public.consume_quota(p_user_id, 'docx');

    IF v_result->>'allowed' IS DISTINCT FROM 'true'
       OR v_result->>'plan' IN ('enterprise', 'legacy_unlimited') THEN
        RETURN v_result;
    END IF;

    v_reservation_id := (v_result->>'reservation_id')::UUID;
    v_expires_at := NOW() + INTERVAL '60 minutes';
    UPDATE public.quota_reservations
    SET reservation_purpose = 'draft',
        expires_at = v_expires_at
    WHERE id = v_reservation_id
      AND user_id = p_user_id
      AND action = 'docx'
      AND released_at IS NULL
      AND completed_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Could not mark DOCX draft reservation';
    END IF;

    RETURN v_result || jsonb_build_object('expires_at', v_expires_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_docx_reservation(
    p_user_id UUID,
    p_reservation_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_expires_at TIMESTAMPTZ;
    v_released_at TIMESTAMPTZ;
    v_completed_at TIMESTAMPTZ;
BEGIN
    PERFORM 1
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('completed', FALSE, 'reason', 'invalid');
    END IF;

    SELECT expires_at, released_at, completed_at
    INTO v_expires_at, v_released_at, v_completed_at
    FROM public.quota_reservations
    WHERE id = p_reservation_id
      AND user_id = p_user_id
      AND action = 'docx'
      AND reservation_purpose = 'draft'
    FOR UPDATE;

    IF NOT FOUND OR v_released_at IS NOT NULL THEN
        RETURN jsonb_build_object('completed', FALSE, 'reason', 'invalid');
    END IF;
    IF v_completed_at IS NOT NULL THEN
        RETURN jsonb_build_object('completed', FALSE, 'reason', 'already_completed');
    END IF;
    IF v_expires_at IS NULL OR v_expires_at <= NOW() THEN
        PERFORM public.release_expired_docx_draft_reservations(p_user_id);
        RETURN jsonb_build_object('completed', FALSE, 'reason', 'expired');
    END IF;

    UPDATE public.quota_reservations
    SET completed_at = NOW(),
        expires_at = NULL
    WHERE id = p_reservation_id
      AND user_id = p_user_id
      AND action = 'docx'
      AND reservation_purpose = 'draft'
      AND released_at IS NULL
      AND completed_at IS NULL;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('completed', FALSE, 'reason', 'invalid');
    END IF;

    RETURN jsonb_build_object('completed', TRUE);
END;
$function$;

REVOKE ALL ON FUNCTION public.release_quota(UUID, TEXT, TEXT, DATE, UUID)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.release_expired_docx_draft_reservations(UUID)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reserve_docx_draft(UUID)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.complete_docx_reservation(UUID, UUID)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.release_quota(UUID, TEXT, TEXT, DATE, UUID)
TO service_role;
GRANT EXECUTE ON FUNCTION public.release_expired_docx_draft_reservations(UUID)
TO service_role;
GRANT EXECUTE ON FUNCTION public.reserve_docx_draft(UUID)
TO service_role;
GRANT EXECUTE ON FUNCTION public.complete_docx_reservation(UUID, UUID)
TO service_role;

COMMIT;
