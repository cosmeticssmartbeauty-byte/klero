-- Płatności webowe Stripe: abonament Standard i pojedyncze pobranie DOCX.
-- Wymaga wcześniejszego zastosowania billing_quota.sql.

ALTER TABLE public.user_profiles
ADD COLUMN IF NOT EXISTS stripe_customer_id TEXT;

CREATE TABLE IF NOT EXISTS public.stripe_docx_purchases (
    session_id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.stripe_docx_purchases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stripe_docx_purchases FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.stripe_docx_purchases TO service_role;

CREATE OR REPLACE FUNCTION public.record_stripe_docx_purchase(
    p_user_id UUID,
    p_session_id TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_owner UUID;
BEGIN
    IF p_user_id IS NULL OR p_session_id IS NULL OR btrim(p_session_id) = '' THEN
        RETURN 'invalid';
    END IF;

    PERFORM 1 FROM public.user_profiles WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'profile_not_found';
    END IF;

    INSERT INTO public.stripe_docx_purchases (session_id, user_id)
    VALUES (p_session_id, p_user_id)
    ON CONFLICT DO NOTHING;

    IF FOUND THEN
        UPDATE public.user_profiles
        SET docx_credits = docx_credits + 1
        WHERE id = p_user_id;
        RETURN 'applied';
    END IF;

    SELECT user_id INTO v_owner
    FROM public.stripe_docx_purchases WHERE session_id = p_session_id;
    IF v_owner = p_user_id THEN
        RETURN 'duplicate';
    END IF;
    RETURN 'conflict';
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_stripe_standard(
    p_user_id UUID,
    p_plan TEXT,
    p_expires_at TIMESTAMPTZ,
    p_customer_id TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
BEGIN
    IF p_plan IS NULL
       OR p_plan NOT IN ('free', 'std_1m', 'std_3m', 'std_6m', 'std_12m')
       OR (p_plan = 'free' AND p_expires_at IS NOT NULL)
       OR (p_plan <> 'free' AND p_expires_at IS NULL) THEN
        RETURN 'invalid';
    END IF;

    SELECT * INTO v_profile
    FROM public.user_profiles WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'profile_not_found';
    END IF;
    IF v_profile.subscription_plan_code NOT IN (
        'free', 'std_1m', 'std_3m', 'std_6m', 'std_12m'
    ) THEN
        RETURN 'plan_conflict';
    END IF;

    UPDATE public.user_profiles
    SET subscription_plan_code = p_plan,
        subscription_expires_at = p_expires_at,
        is_pro_subscriber = p_plan <> 'free',
        stripe_customer_id = COALESCE(p_customer_id, stripe_customer_id)
    WHERE id = p_user_id;
    RETURN 'updated';
END;
$function$;

REVOKE ALL ON FUNCTION public.record_stripe_docx_purchase(UUID, TEXT)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_stripe_standard(UUID, TEXT, TIMESTAMPTZ, TEXT)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_stripe_docx_purchase(UUID, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.sync_stripe_standard(UUID, TEXT, TIMESTAMPTZ, TEXT) TO service_role;
