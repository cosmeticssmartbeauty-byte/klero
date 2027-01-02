ALTER TABLE public.user_profiles
    ADD COLUMN IF NOT EXISTS is_enterprise BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS enterprise_expires_at TIMESTAMPTZ;

ALTER TABLE public.app_promo_config
    ADD COLUMN IF NOT EXISTS enterprise_monthly_price_pln NUMERIC(10, 2)
        NOT NULL DEFAULT 499.00
        CHECK (enterprise_monthly_price_pln >= 0);

CREATE OR REPLACE FUNCTION public.consume_analysis_credit(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
    v_cap_individual INT;
    v_cap_business INT;
    v_effective_cap INT;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role'
       AND auth.uid() IS DISTINCT FROM p_user_id THEN
        RETURN FALSE;
    END IF;

    SELECT *
    INTO v_profile
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF v_profile.usage_reset_at <= NOW() THEN
        UPDATE public.user_profiles
        SET monthly_usage_count = 0,
            usage_reset_at = NOW() + INTERVAL '30 days',
            updated_at = NOW()
        WHERE id = p_user_id;
        v_profile.monthly_usage_count := 0;
    END IF;

    IF v_profile.is_enterprise
       AND (
           v_profile.enterprise_expires_at IS NULL
           OR v_profile.enterprise_expires_at > NOW()
       ) THEN
        UPDATE public.user_profiles
        SET monthly_usage_count = monthly_usage_count + 1,
            updated_at = NOW()
        WHERE id = p_user_id;
        RETURN TRUE;
    END IF;

    SELECT lifetime_cap_individual, lifetime_cap_business
    INTO v_cap_individual, v_cap_business
    FROM public.app_promo_config
    WHERE id = 1;

    IF v_profile.account_type = 'business' THEN
        v_effective_cap := COALESCE(v_cap_business, 20);
    ELSE
        v_effective_cap := COALESCE(v_cap_individual, 10);
    END IF;

    IF v_profile.is_lifetime THEN
        IF v_profile.monthly_usage_count < v_effective_cap THEN
            UPDATE public.user_profiles
            SET monthly_usage_count = monthly_usage_count + 1,
                updated_at = NOW()
            WHERE id = p_user_id;
            RETURN TRUE;
        END IF;
        RETURN FALSE;
    END IF;

    IF v_profile.is_pro
       AND (
           v_profile.pro_expires_at IS NULL
           OR v_profile.pro_expires_at > NOW()
       ) THEN
        UPDATE public.user_profiles
        SET monthly_usage_count = monthly_usage_count + 1,
            updated_at = NOW()
        WHERE id = p_user_id;
        RETURN TRUE;
    END IF;

    IF v_profile.free_analyses_left > 0 THEN
        UPDATE public.user_profiles
        SET free_analyses_left = free_analyses_left - 1,
            monthly_usage_count = monthly_usage_count + 1,
            updated_at = NOW()
        WHERE id = p_user_id;
        RETURN TRUE;
    END IF;

    IF v_profile.paid_credits > 0 THEN
        UPDATE public.user_profiles
        SET paid_credits = paid_credits - 1,
            monthly_usage_count = monthly_usage_count + 1,
            updated_at = NOW()
        WHERE id = p_user_id;
        RETURN TRUE;
    END IF;

    RETURN FALSE;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_analysis_credit(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_analysis_credit(UUID)
    TO authenticated, service_role;
