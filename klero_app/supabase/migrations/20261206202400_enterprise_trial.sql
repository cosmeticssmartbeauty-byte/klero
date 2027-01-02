ALTER TABLE public.user_profiles
    ADD COLUMN IF NOT EXISTS enterprise_trial_used BOOLEAN NOT NULL DEFAULT FALSE;

ALTER TABLE public.app_promo_config
    ADD COLUMN IF NOT EXISTS enterprise_trial_days INT NOT NULL DEFAULT 7
        CHECK (enterprise_trial_days > 0);

CREATE OR REPLACE FUNCTION public.start_enterprise_trial(p_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
    v_trial_days INT;
    v_expires_at TIMESTAMPTZ;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RETURN jsonb_build_object('status', 'forbidden');
    END IF;

    SELECT *
    INTO v_profile
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'profile_not_found');
    END IF;

    IF v_profile.account_type <> 'business' THEN
        RETURN jsonb_build_object('status', 'business_required');
    END IF;

    IF v_profile.enterprise_trial_used THEN
        RETURN jsonb_build_object('status', 'already_used');
    END IF;

    IF v_profile.is_lifetime
       OR (
           v_profile.is_pro
           AND (
               v_profile.pro_expires_at IS NULL
               OR v_profile.pro_expires_at > NOW()
           )
       )
       OR (
           v_profile.is_enterprise
           AND (
               v_profile.enterprise_expires_at IS NULL
               OR v_profile.enterprise_expires_at > NOW()
           )
       ) THEN
        RETURN jsonb_build_object('status', 'active_plan');
    END IF;

    SELECT enterprise_trial_days
    INTO v_trial_days
    FROM public.app_promo_config
    WHERE id = 1;
    v_trial_days := COALESCE(v_trial_days, 7);
    IF v_trial_days <= 0 THEN
        RAISE EXCEPTION 'enterprise_trial_days must be greater than zero';
    END IF;

    v_expires_at := NOW() + make_interval(days => v_trial_days);

    UPDATE public.user_profiles
    SET enterprise_trial_used = TRUE,
        is_enterprise = TRUE,
        enterprise_expires_at = v_expires_at,
        updated_at = NOW()
    WHERE id = p_user_id;

    RETURN jsonb_build_object(
        'status', 'started',
        'expires_at', v_expires_at
    );
END;
$$;

REVOKE ALL ON FUNCTION public.start_enterprise_trial(UUID)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.start_enterprise_trial(UUID)
    TO service_role;
