DROP FUNCTION IF EXISTS public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, BOOLEAN, TIMESTAMPTZ
);

CREATE FUNCTION public.apply_billing_event(
    p_provider TEXT,
    p_event_id TEXT,
    p_user_id UUID,
    p_paid_credits INT,
    p_is_pro BOOLEAN,
    p_pro_expires_at TIMESTAMPTZ,
    p_is_lifetime BOOLEAN DEFAULT NULL,
    p_is_enterprise BOOLEAN DEFAULT NULL,
    p_enterprise_expires_at TIMESTAMPTZ DEFAULT NULL,
    p_enterprise_trial_used BOOLEAN DEFAULT NULL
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
       OR (p_is_pro IS NULL AND p_pro_expires_at IS NOT NULL)
       OR (p_is_enterprise IS NULL AND p_enterprise_expires_at IS NOT NULL)
       OR (
           p_is_enterprise IS TRUE
           AND p_enterprise_expires_at IS NULL
           AND p_provider <> 'stripe'
       ) THEN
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
        is_enterprise = COALESCE(p_is_enterprise, is_enterprise),
        enterprise_expires_at = CASE
            WHEN p_is_enterprise IS NULL THEN enterprise_expires_at
            ELSE p_enterprise_expires_at
        END,
        enterprise_trial_used = COALESCE(
            p_enterprise_trial_used,
            enterprise_trial_used
        ),
        account_type = CASE
            WHEN p_is_enterprise IS TRUE THEN 'business'
            ELSE account_type
        END,
        updated_at = NOW()
    WHERE id = p_user_id;

    RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, BOOLEAN, TIMESTAMPTZ, BOOLEAN
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_billing_event(
    TEXT, TEXT, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, BOOLEAN, TIMESTAMPTZ, BOOLEAN
) TO service_role;
