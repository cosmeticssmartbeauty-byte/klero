ALTER TABLE public.user_profiles
    ADD COLUMN IF NOT EXISTS account_type TEXT NOT NULL DEFAULT 'individual'
        CHECK (account_type IN ('individual', 'business'));

ALTER TABLE public.app_promo_config
    DROP COLUMN IF EXISTS lifetime_monthly_cap,
    ADD COLUMN IF NOT EXISTS lifetime_cap_individual INT NOT NULL DEFAULT 10
        CHECK (lifetime_cap_individual >= 0),
    ADD COLUMN IF NOT EXISTS lifetime_cap_business INT NOT NULL DEFAULT 20
        CHECK (lifetime_cap_business >= 0);

UPDATE public.app_promo_config
SET lifetime_cap_individual = 10,
    lifetime_cap_business = 20
WHERE id = 1;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_account_type TEXT;
BEGIN
    v_account_type := COALESCE(
        NEW.raw_user_meta_data->>'account_type',
        'individual'
    );
    IF v_account_type NOT IN ('individual', 'business') THEN
        v_account_type := 'individual';
    END IF;

    INSERT INTO public.user_profiles (
        id,
        email,
        account_type,
        free_analyses_left,
        paid_credits,
        is_pro
    )
    VALUES (NEW.id, NEW.email, v_account_type, 1, 0, FALSE);

    RETURN NEW;
END;
$$;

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

    SELECT lifetime_cap_individual, lifetime_cap_business
    INTO v_cap_individual, v_cap_business
    FROM public.app_promo_config
    WHERE id = 1;

    v_cap_individual := COALESCE(v_cap_individual, 10);
    v_cap_business := COALESCE(v_cap_business, 20);
    IF v_profile.account_type = 'business' THEN
        v_effective_cap := v_cap_business;
    ELSE
        v_effective_cap := v_cap_individual;
    END IF;

    IF v_profile.usage_reset_at <= NOW() THEN
        UPDATE public.user_profiles
        SET monthly_usage_count = 0,
            usage_reset_at = NOW() + INTERVAL '30 days',
            updated_at = NOW()
        WHERE id = p_user_id;
        v_profile.monthly_usage_count := 0;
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
