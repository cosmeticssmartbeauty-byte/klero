CREATE TABLE public.user_profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email TEXT,
    free_analyses_left INT NOT NULL DEFAULT 1,
    paid_credits INT NOT NULL DEFAULT 0,
    is_pro BOOLEAN NOT NULL DEFAULT FALSE,
    pro_expires_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own profile"
    ON public.user_profiles
    FOR SELECT
    TO authenticated
    USING (auth.uid() = id);

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.user_profiles (
        id,
        email,
        free_analyses_left,
        paid_credits,
        is_pro
    )
    VALUES (NEW.id, NEW.email, 1, 0, FALSE);

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_new_user();

CREATE OR REPLACE FUNCTION public.consume_analysis_credit(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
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

    IF v_profile.is_pro
       AND (v_profile.pro_expires_at IS NULL OR v_profile.pro_expires_at > NOW()) THEN
        RETURN TRUE;
    END IF;

    IF v_profile.free_analyses_left > 0 THEN
        UPDATE public.user_profiles
        SET free_analyses_left = free_analyses_left - 1,
            updated_at = NOW()
        WHERE id = p_user_id;

        RETURN TRUE;
    END IF;

    IF v_profile.paid_credits > 0 THEN
        UPDATE public.user_profiles
        SET paid_credits = paid_credits - 1,
            updated_at = NOW()
        WHERE id = p_user_id;

        RETURN TRUE;
    END IF;

    RETURN FALSE;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_analysis_credit(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_analysis_credit(UUID) TO authenticated, service_role;

CREATE TABLE public.billing_webhook_events (
    provider TEXT NOT NULL CHECK (provider IN ('revenuecat', 'stripe')),
    event_id TEXT NOT NULL,
    processed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (provider, event_id)
);

ALTER TABLE public.billing_webhook_events ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.apply_billing_event(
    p_provider TEXT,
    p_event_id TEXT,
    p_user_id UUID,
    p_paid_credits INT,
    p_is_pro BOOLEAN,
    p_pro_expires_at TIMESTAMPTZ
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
        updated_at = NOW()
    WHERE id = p_user_id;

    RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ
) TO service_role;
