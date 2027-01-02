ALTER TABLE public.user_profiles
    ADD COLUMN IF NOT EXISTS is_lifetime BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS monthly_usage_count INT NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS usage_reset_at TIMESTAMPTZ NOT NULL
        DEFAULT (NOW() + INTERVAL '30 days');

CREATE TABLE IF NOT EXISTS public.app_promo_config (
    id INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    promo_active BOOLEAN NOT NULL DEFAULT TRUE,
    promo_name TEXT NOT NULL DEFAULT 'Oferta Założycielska — 12 Miesięcy Na Start',
    promo_ends_at TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '12 months'),
    single_letter_price_pln NUMERIC(10, 2) NOT NULL DEFAULT 5.00
        CHECK (single_letter_price_pln >= 0),
    lifetime_price_pln NUMERIC(10, 2) NOT NULL DEFAULT 25.00
        CHECK (lifetime_price_pln >= 0),
    lifetime_monthly_cap INT NOT NULL DEFAULT 30
        CHECK (lifetime_monthly_cap >= 0)
);

INSERT INTO public.app_promo_config (id)
VALUES (1)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.app_promo_config ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone can read promo config"
    ON public.app_promo_config;
CREATE POLICY "Anyone can read promo config"
    ON public.app_promo_config
    FOR SELECT
    TO authenticated
    USING (TRUE);
GRANT SELECT ON public.app_promo_config TO authenticated;

CREATE OR REPLACE FUNCTION public.consume_analysis_credit(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
    v_cap INT;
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

    SELECT lifetime_monthly_cap
    INTO v_cap
    FROM public.app_promo_config
    WHERE id = 1;
    v_cap := COALESCE(v_cap, 30);

    IF v_profile.usage_reset_at <= NOW() THEN
        UPDATE public.user_profiles
        SET monthly_usage_count = 0,
            usage_reset_at = NOW() + INTERVAL '30 days',
            updated_at = NOW()
        WHERE id = p_user_id;
        v_profile.monthly_usage_count := 0;
    END IF;

    IF v_profile.is_lifetime THEN
        IF v_profile.monthly_usage_count < v_cap THEN
            UPDATE public.user_profiles
            SET monthly_usage_count = monthly_usage_count + 1,
                updated_at = NOW()
            WHERE id = p_user_id;
            RETURN TRUE;
        END IF;
        RETURN FALSE;
    END IF;

    IF v_profile.is_pro
       AND (v_profile.pro_expires_at IS NULL OR v_profile.pro_expires_at > NOW()) THEN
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

DROP FUNCTION IF EXISTS public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ
);

CREATE FUNCTION public.apply_billing_event(
    p_provider TEXT,
    p_event_id TEXT,
    p_user_id UUID,
    p_paid_credits INT,
    p_is_pro BOOLEAN,
    p_pro_expires_at TIMESTAMPTZ,
    p_is_lifetime BOOLEAN DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_inserted_rows INT;
BEGIN
    IF auth.role() IS DISTINCT FROM 'service_role' THEN
        RETURN FALSE;
    END IF;

    IF p_provider NOT IN ('revenuecat', 'stripe')
       OR p_event_id IS NULL
       OR length(p_event_id) = 0
       OR p_user_id IS NULL
       OR p_paid_credits IS NULL
       OR p_paid_credits < 0
       OR (p_is_pro IS NULL AND p_pro_expires_at IS NOT NULL) THEN
        RETURN FALSE;
    END IF;

    PERFORM 1
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    INSERT INTO public.billing_webhook_events (provider, event_id)
    VALUES (p_provider, p_event_id)
    ON CONFLICT (provider, event_id) DO NOTHING;

    GET DIAGNOSTICS v_inserted_rows = ROW_COUNT;
    IF v_inserted_rows = 0 THEN
        RETURN FALSE;
    END IF;

    UPDATE public.user_profiles
    SET paid_credits = paid_credits + p_paid_credits,
        is_pro = COALESCE(p_is_pro, is_pro),
        pro_expires_at = CASE
            WHEN p_is_pro IS NULL THEN pro_expires_at
            ELSE p_pro_expires_at
        END,
        is_lifetime = COALESCE(p_is_lifetime, is_lifetime),
        updated_at = NOW()
    WHERE id = p_user_id;

    RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN
) TO service_role;
