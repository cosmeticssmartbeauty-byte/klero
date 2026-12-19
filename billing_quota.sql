ALTER TABLE public.user_profiles
ADD COLUMN IF NOT EXISTS free_monthly_analyses_used INT NOT NULL DEFAULT 0,
ADD COLUMN IF NOT EXISTS free_monthly_period_start DATE NOT NULL
    DEFAULT (DATE_TRUNC('month', NOW() AT TIME ZONE 'UTC')::DATE),
ADD COLUMN IF NOT EXISTS docx_credits INT NOT NULL DEFAULT 0,
ADD COLUMN IF NOT EXISTS is_pro_subscriber BOOLEAN NOT NULL DEFAULT FALSE,
ADD COLUMN IF NOT EXISTS subscription_plan_code TEXT NOT NULL DEFAULT 'free',
ADD COLUMN IF NOT EXISTS subscription_expires_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS revenuecat_standard_sync_ms BIGINT NOT NULL DEFAULT 0,
ADD COLUMN IF NOT EXISTS monthly_usage_count INT NOT NULL DEFAULT 0,
ADD COLUMN IF NOT EXISTS standard_monthly_analysis_count INT NOT NULL DEFAULT 0,
ADD COLUMN IF NOT EXISTS monthly_docx_download_count INT NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.quota_reservations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    action TEXT NOT NULL CHECK (action IN ('analysis', 'docx')),
    plan TEXT NOT NULL CHECK (plan IN ('free', 'standard', 'legacy_credit', 'legacy_lifetime')),
    period DATE NOT NULL,
    released_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    reservation_purpose TEXT NOT NULL DEFAULT 'operation'
        CHECK (reservation_purpose IN ('operation', 'draft')),
    expires_at TIMESTAMPTZ,
    completed_at TIMESTAMPTZ
);

ALTER TABLE public.quota_reservations
ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
ADD COLUMN IF NOT EXISTS reservation_purpose TEXT NOT NULL DEFAULT 'operation'
    CHECK (reservation_purpose IN ('operation', 'draft')),
ADD COLUMN IF NOT EXISTS expires_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;

ALTER TABLE public.quota_reservations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.quota_reservations
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.quota_reservations
TO service_role;

CREATE TABLE IF NOT EXISTS public.revenuecat_docx_purchases (
    environment TEXT NOT NULL CHECK (environment IN ('SANDBOX', 'PRODUCTION')),
    store TEXT NOT NULL CHECK (store IN ('APP_STORE', 'PLAY_STORE', 'TEST_STORE')),
    transaction_id TEXT NOT NULL,
    event_id TEXT NOT NULL UNIQUE,
    user_id UUID NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (environment, store, transaction_id)
);

CREATE TABLE IF NOT EXISTS public.stripe_docx_purchases (
    session_id TEXT PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES public.user_profiles(id) ON DELETE CASCADE,
    payment_intent_id TEXT,
    amount_total INT,
    currency TEXT,
    credit_granted BOOLEAN NOT NULL DEFAULT TRUE,
    refund_tracking_ready BOOLEAN NOT NULL DEFAULT FALSE,
    used_reservation_id UUID REFERENCES public.quota_reservations(id),
    refunded_at TIMESTAMPTZ,
    refund_event_id TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.stripe_docx_purchases
ADD COLUMN IF NOT EXISTS payment_intent_id TEXT,
ADD COLUMN IF NOT EXISTS amount_total INT,
ADD COLUMN IF NOT EXISTS currency TEXT,
ADD COLUMN IF NOT EXISTS credit_granted BOOLEAN NOT NULL DEFAULT TRUE,
ADD COLUMN IF NOT EXISTS refund_tracking_ready BOOLEAN NOT NULL DEFAULT FALSE,
ADD COLUMN IF NOT EXISTS used_reservation_id UUID REFERENCES public.quota_reservations(id),
ADD COLUMN IF NOT EXISTS refunded_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS refund_event_id TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS stripe_docx_purchases_payment_intent_uidx
ON public.stripe_docx_purchases(payment_intent_id)
WHERE payment_intent_id IS NOT NULL;

ALTER TABLE public.stripe_docx_purchases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stripe_docx_purchases FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.stripe_docx_purchases TO service_role;

ALTER TABLE public.revenuecat_docx_purchases
ADD COLUMN IF NOT EXISTS tracked_credit BOOLEAN NOT NULL DEFAULT FALSE,
ADD COLUMN IF NOT EXISTS used_reservation_id UUID REFERENCES public.quota_reservations(id),
ADD COLUMN IF NOT EXISTS refunded_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS refund_event_id TEXT;

ALTER TABLE public.revenuecat_docx_purchases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.revenuecat_docx_purchases FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.revenuecat_docx_purchases TO service_role;

CREATE TABLE IF NOT EXISTS public.revenuecat_reconciliation_queue (
    event_id TEXT PRIMARY KEY,
    event_type TEXT NOT NULL,
    details JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_at TIMESTAMPTZ,
    resolution_action TEXT,
    resolution_note TEXT,
    resolved_by TEXT
);

ALTER TABLE public.revenuecat_reconciliation_queue
ADD COLUMN IF NOT EXISTS resolution_action TEXT,
ADD COLUMN IF NOT EXISTS resolution_note TEXT,
ADD COLUMN IF NOT EXISTS resolved_by TEXT;

ALTER TABLE public.revenuecat_reconciliation_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.revenuecat_reconciliation_queue
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.revenuecat_reconciliation_queue
TO service_role;

CREATE TABLE IF NOT EXISTS public.stripe_enterprise_reconciliation_queue (
    event_id TEXT PRIMARY KEY,
    event_type TEXT NOT NULL,
    details JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_at TIMESTAMPTZ
);

ALTER TABLE public.stripe_enterprise_reconciliation_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stripe_enterprise_reconciliation_queue
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.stripe_enterprise_reconciliation_queue
TO service_role;

CREATE OR REPLACE FUNCTION public.queue_stripe_enterprise_reconciliation(
    p_event_id TEXT,
    p_event_type TEXT,
    p_details JSONB
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_item public.stripe_enterprise_reconciliation_queue%ROWTYPE;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_event_type IS NULL OR p_event_type NOT IN (
           'checkout.session.completed',
           'customer.subscription.created',
           'customer.subscription.updated',
           'customer.subscription.deleted'
       )
       OR p_details IS NULL OR jsonb_typeof(p_details) <> 'object' THEN
        RETURN 'invalid';
    END IF;
    INSERT INTO public.stripe_enterprise_reconciliation_queue (event_id, event_type, details)
    VALUES (p_event_id, p_event_type, p_details)
    ON CONFLICT (event_id) DO NOTHING;
    IF FOUND THEN
        RETURN 'queued';
    END IF;
    SELECT * INTO v_item FROM public.stripe_enterprise_reconciliation_queue
    WHERE event_id = p_event_id;
    IF v_item.event_type = p_event_type AND v_item.details = p_details THEN
        IF v_item.resolved_at IS NOT NULL THEN
            RETURN 'resolved';
        END IF;
        RETURN 'duplicate';
    END IF;
    RETURN 'conflict';
END;
$function$;

CREATE OR REPLACE FUNCTION public.queue_revenuecat_reconciliation(
    p_event_id TEXT,
    p_event_type TEXT,
    p_details JSONB
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_item public.revenuecat_reconciliation_queue%ROWTYPE;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_event_type IS NULL OR p_event_type NOT IN (
           'TRANSFER', 'CANCELLATION', 'REFUND_REVERSED'
       )
       OR p_details IS NULL OR jsonb_typeof(p_details) <> 'object' THEN
        RETURN 'invalid';
    END IF;

    IF p_event_type IN ('CANCELLATION', 'REFUND_REVERSED')
       AND p_details->>'environment' IS NOT NULL
       AND p_details->>'store' IS NOT NULL
       AND p_details->>'transaction_id' IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(jsonb_build_array(
            p_details->>'environment', p_details->>'store',
            btrim(p_details->>'transaction_id')
        )::TEXT, 0));
    END IF;

    INSERT INTO public.revenuecat_reconciliation_queue (event_id, event_type, details)
    VALUES (p_event_id, p_event_type, p_details)
    ON CONFLICT (event_id) DO NOTHING;
    IF FOUND THEN
        RETURN 'queued';
    END IF;

    SELECT * INTO v_item FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id;
    IF v_item.event_type = p_event_type AND v_item.details = p_details THEN
        IF v_item.resolved_at IS NOT NULL THEN
            RETURN 'resolved';
        END IF;
        RETURN 'duplicate';
    END IF;
    RETURN 'conflict';
END;
$function$;

CREATE OR REPLACE FUNCTION public.resolve_docx_reconciliation_without_balance_change(
    p_event_id TEXT,
    p_operator TEXT,
    p_note TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_item public.revenuecat_reconciliation_queue%ROWTYPE;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_operator IS NULL OR length(btrim(p_operator)) < 2
       OR length(btrim(p_operator)) > 80
       OR p_note IS NULL OR length(btrim(p_note)) < 10
       OR length(btrim(p_note)) > 1000 THEN
        RETURN 'invalid';
    END IF;

    SELECT * INTO v_item
    FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'not_found';
    END IF;
    IF v_item.resolved_at IS NOT NULL THEN
        RETURN 'already_resolved';
    END IF;
    IF v_item.event_type NOT IN ('CANCELLATION', 'REFUND_REVERSED')
       OR split_part(lower(COALESCE(v_item.details->>'product_id', '')), ':', 1)
           <> 'klero_docx_single_2pln' THEN
        RETURN 'invalid';
    END IF;

    UPDATE public.revenuecat_reconciliation_queue
    SET resolved_at = NOW(),
        resolution_action = 'manual_no_balance_change',
        resolution_note = btrim(p_note),
        resolved_by = btrim(p_operator)
    WHERE event_id = p_event_id;
    RETURN 'resolved';
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_revenuecat_docx_purchase(
    p_user_id UUID,
    p_environment TEXT,
    p_store TEXT,
    p_transaction_id TEXT,
    p_event_id TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_purchase public.revenuecat_docx_purchases%ROWTYPE;
BEGIN
    IF p_user_id IS NULL
       OR p_environment IS NULL OR p_environment NOT IN ('SANDBOX', 'PRODUCTION')
       OR p_store IS NULL OR p_store NOT IN ('APP_STORE', 'PLAY_STORE', 'TEST_STORE')
       OR (p_store = 'TEST_STORE' AND p_environment <> 'SANDBOX')
       OR p_transaction_id IS NULL OR btrim(p_transaction_id) = ''
       OR p_transaction_id <> btrim(p_transaction_id)
       OR p_event_id IS NULL OR btrim(p_event_id) = '' THEN
        RETURN 'invalid';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(jsonb_build_array(
        p_environment, p_store, btrim(p_transaction_id)
    )::TEXT, 0));
    PERFORM 1 FROM public.user_profiles WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'profile_not_found';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.revenuecat_docx_purchases
        WHERE environment = p_environment AND store = p_store
          AND transaction_id = p_transaction_id
    ) AND EXISTS (
        SELECT 1 FROM public.revenuecat_reconciliation_queue
        WHERE event_type IN ('CANCELLATION', 'REFUND_REVERSED')
          AND details->>'environment' = p_environment
          AND details->>'store' = p_store
          AND btrim(details->>'transaction_id') = p_transaction_id
    ) THEN
        RETURN 'pending_reconciliation';
    END IF;

    INSERT INTO public.revenuecat_docx_purchases
        (environment, store, transaction_id, event_id, user_id, tracked_credit)
    VALUES (p_environment, p_store, p_transaction_id, p_event_id, p_user_id, TRUE)
    ON CONFLICT DO NOTHING;

    IF FOUND THEN
        UPDATE public.user_profiles
        SET docx_credits = docx_credits + 1
        WHERE id = p_user_id;
        RETURN 'applied';
    END IF;

    SELECT * INTO v_purchase
    FROM public.revenuecat_docx_purchases WHERE event_id = p_event_id;
    IF FOUND AND (
        v_purchase.user_id <> p_user_id
        OR v_purchase.environment <> p_environment
        OR v_purchase.store <> p_store
        OR v_purchase.transaction_id <> p_transaction_id
    ) THEN
        RETURN 'conflict';
    END IF;
    SELECT * INTO v_purchase
    FROM public.revenuecat_docx_purchases
    WHERE environment = p_environment AND store = p_store
      AND transaction_id = p_transaction_id;
    IF FOUND AND v_purchase.user_id = p_user_id THEN
        RETURN 'duplicate';
    END IF;
    RETURN 'conflict';
END;
$function$;

CREATE OR REPLACE FUNCTION public.refund_unused_revenuecat_docx(
    p_event_id TEXT,
    p_user_id UUID
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_item public.revenuecat_reconciliation_queue%ROWTYPE;
    v_purchase public.revenuecat_docx_purchases%ROWTYPE;
    v_credits INT;
    v_available BIGINT;
BEGIN
    SELECT * INTO v_item FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id;
    IF NOT FOUND OR p_user_id IS NULL OR v_item.event_type <> 'CANCELLATION'
       OR v_item.details->>'cancel_reason' IS DISTINCT FROM 'CUSTOMER_SUPPORT'
       OR v_item.details->>'app_user_id' IS DISTINCT FROM p_user_id::TEXT
       OR split_part(lower(COALESCE(v_item.details->>'product_id', '')), ':', 1)
           <> 'klero_docx_single_2pln'
       OR COALESCE(v_item.details->>'environment', '') NOT IN ('SANDBOX', 'PRODUCTION')
       OR COALESCE(v_item.details->>'store', '') NOT IN ('APP_STORE', 'PLAY_STORE', 'TEST_STORE')
       OR (v_item.details->>'store' = 'TEST_STORE'
           AND v_item.details->>'environment' <> 'SANDBOX')
       OR NULLIF(btrim(v_item.details->>'transaction_id'), '') IS NULL THEN
        RETURN 'manual';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(jsonb_build_array(
        v_item.details->>'environment', v_item.details->>'store',
        btrim(v_item.details->>'transaction_id')
    )::TEXT, 0));
    PERFORM public.release_expired_docx_draft_reservations(p_user_id);
    SELECT docx_credits INTO v_credits FROM public.user_profiles
    WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'manual';
    END IF;
    SELECT * INTO v_item FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id FOR UPDATE;
    IF v_item.resolved_at IS NOT NULL THEN
        RETURN 'resolved';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.revenuecat_reconciliation_queue q
        WHERE q.event_type = 'REFUND_REVERSED'
          AND q.details->>'environment' = v_item.details->>'environment'
          AND q.details->>'store' = v_item.details->>'store'
          AND btrim(q.details->>'transaction_id') =
              btrim(v_item.details->>'transaction_id')
    ) THEN
        RETURN 'manual';
    END IF;
    SELECT * INTO v_purchase FROM public.revenuecat_docx_purchases
    WHERE environment = v_item.details->>'environment'
      AND store = v_item.details->>'store'
      AND transaction_id = btrim(v_item.details->>'transaction_id')
      AND user_id = p_user_id;
    IF NOT FOUND OR NOT v_purchase.tracked_credit
       OR v_purchase.used_reservation_id IS NOT NULL THEN
        RETURN 'manual';
    END IF;
    IF v_purchase.refunded_at IS NOT NULL THEN
        UPDATE public.revenuecat_reconciliation_queue SET resolved_at = NOW()
        WHERE event_id = p_event_id;
        RETURN 'resolved';
    END IF;

    SELECT count(*) INTO v_available FROM public.revenuecat_docx_purchases
    WHERE user_id = p_user_id AND tracked_credit
      AND used_reservation_id IS NULL AND refunded_at IS NULL;
    IF v_credits < v_available THEN
        RETURN 'manual';
    END IF;

    UPDATE public.revenuecat_docx_purchases
    SET refunded_at = NOW(), refund_event_id = p_event_id
    WHERE environment = v_purchase.environment AND store = v_purchase.store
      AND transaction_id = v_purchase.transaction_id;
    UPDATE public.user_profiles SET docx_credits = docx_credits - 1
    WHERE id = p_user_id;
    UPDATE public.revenuecat_reconciliation_queue SET resolved_at = NOW()
    WHERE event_id = p_event_id;
    RETURN 'applied';
END;
$function$;

CREATE OR REPLACE FUNCTION public.restore_reversed_revenuecat_docx(
    p_event_id TEXT,
    p_user_id UUID
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_item public.revenuecat_reconciliation_queue%ROWTYPE;
    v_purchase public.revenuecat_docx_purchases%ROWTYPE;
    v_credits INT;
    v_available BIGINT;
BEGIN
    SELECT * INTO v_item FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id;
    IF NOT FOUND OR p_user_id IS NULL OR v_item.event_type <> 'REFUND_REVERSED'
       OR v_item.details->>'app_user_id' IS DISTINCT FROM p_user_id::TEXT
       OR split_part(lower(COALESCE(v_item.details->>'product_id', '')), ':', 1)
           <> 'klero_docx_single_2pln'
       OR COALESCE(v_item.details->>'environment', '') NOT IN ('SANDBOX', 'PRODUCTION')
       OR COALESCE(v_item.details->>'store', '') NOT IN ('APP_STORE', 'PLAY_STORE', 'TEST_STORE')
       OR (v_item.details->>'store' = 'TEST_STORE'
           AND v_item.details->>'environment' <> 'SANDBOX')
       OR NULLIF(btrim(v_item.details->>'transaction_id'), '') IS NULL THEN
        RETURN 'manual';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(jsonb_build_array(
        v_item.details->>'environment', v_item.details->>'store',
        btrim(v_item.details->>'transaction_id')
    )::TEXT, 0));
    PERFORM public.release_expired_docx_draft_reservations(p_user_id);
    SELECT docx_credits INTO v_credits FROM public.user_profiles
    WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'manual';
    END IF;
    SELECT * INTO v_item FROM public.revenuecat_reconciliation_queue
    WHERE event_id = p_event_id FOR UPDATE;
    IF v_item.resolved_at IS NOT NULL THEN
        RETURN 'resolved';
    END IF;
    SELECT * INTO v_purchase FROM public.revenuecat_docx_purchases
    WHERE environment = v_item.details->>'environment'
      AND store = v_item.details->>'store'
      AND transaction_id = btrim(v_item.details->>'transaction_id')
      AND user_id = p_user_id;
    IF NOT FOUND OR NOT v_purchase.tracked_credit
       OR v_purchase.used_reservation_id IS NOT NULL
       OR v_purchase.refunded_at IS NULL
       OR v_purchase.refund_event_id IS NULL THEN
        RETURN 'manual';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.revenuecat_reconciliation_queue q
        WHERE q.event_id = v_purchase.refund_event_id
          AND q.event_type = 'CANCELLATION' AND q.resolved_at IS NOT NULL
          AND q.details->>'app_user_id' = p_user_id::TEXT
          AND q.details->>'environment' = v_purchase.environment
          AND q.details->>'store' = v_purchase.store
          AND btrim(q.details->>'transaction_id') = v_purchase.transaction_id
    ) OR EXISTS (
        SELECT 1 FROM public.revenuecat_reconciliation_queue q
        WHERE q.event_type IN ('CANCELLATION', 'REFUND_REVERSED')
          AND q.event_id NOT IN (p_event_id, v_purchase.refund_event_id)
          AND q.details->>'environment' = v_purchase.environment
          AND q.details->>'store' = v_purchase.store
          AND btrim(q.details->>'transaction_id') = v_purchase.transaction_id
    ) THEN
        RETURN 'manual';
    END IF;

    SELECT count(*) INTO v_available FROM public.revenuecat_docx_purchases
    WHERE user_id = p_user_id AND tracked_credit
      AND used_reservation_id IS NULL AND refunded_at IS NULL;
    IF v_credits < v_available THEN
        RETURN 'manual';
    END IF;

    UPDATE public.revenuecat_docx_purchases
    SET refunded_at = NULL, refund_event_id = NULL
    WHERE environment = v_purchase.environment AND store = v_purchase.store
      AND transaction_id = v_purchase.transaction_id;
    UPDATE public.user_profiles SET docx_credits = docx_credits + 1
    WHERE id = p_user_id;
    UPDATE public.revenuecat_reconciliation_queue SET resolved_at = NOW()
    WHERE event_id = p_event_id;
    RETURN 'applied';
END;
$function$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        WHERE n.nspname = 'public'
          AND t.relname = 'user_profiles'
          AND c.conname = 'user_profiles_subscription_plan_code_valid'
    ) THEN
        ALTER TABLE public.user_profiles
        ADD CONSTRAINT user_profiles_subscription_plan_code_valid
        CHECK (
            subscription_plan_code IN (
                'free',
                'std_1m',
                'std_3m',
                'std_6m',
                'std_12m',
                'enterprise'
            )
        );
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.sync_revenuecat_standard(
    p_user_id UUID,
    p_snapshot_ms BIGINT,
    p_plan TEXT,
    p_expires_at TIMESTAMPTZ
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
BEGIN
    IF p_snapshot_ms IS NULL OR p_snapshot_ms <= 0
       OR p_plan IS NULL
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
    IF p_snapshot_ms < v_profile.revenuecat_standard_sync_ms THEN
        RETURN 'stale';
    END IF;
    IF p_snapshot_ms = v_profile.revenuecat_standard_sync_ms THEN
        IF v_profile.subscription_plan_code = p_plan
           AND v_profile.subscription_expires_at IS NOT DISTINCT FROM p_expires_at THEN
            RETURN 'duplicate';
        END IF;
        RETURN 'snapshot_conflict';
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
        revenuecat_standard_sync_ms = p_snapshot_ms
    WHERE id = p_user_id;
    RETURN 'updated';
END;
$function$;

CREATE OR REPLACE FUNCTION public.consume_quota(
    p_user_id UUID,
    p_action TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_profile public.user_profiles%ROWTYPE;
    v_now TIMESTAMPTZ := NOW();
    v_period DATE := (
        DATE_TRUNC('month', NOW() AT TIME ZONE 'UTC')
    )::DATE;
    v_plan TEXT;
    v_expiration TIMESTAMPTZ;
    v_cap INT;
    v_used INT;
    v_available BIGINT;
    v_reservation_id UUID;
    v_credit_source TEXT;
    v_purchase_id TEXT;
    v_environment TEXT;
    v_store TEXT;
    v_transaction_id TEXT;
BEGIN
    IF p_action IS NULL OR p_action NOT IN ('analysis', 'docx') THEN
        RETURN jsonb_build_object(
            'allowed', FALSE,
            'reason', 'invalid_action'
        );
    END IF;

    SELECT *
    INTO v_profile
    FROM public.user_profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'allowed', FALSE,
            'reason', 'profile_not_found'
        );
    END IF;

    IF v_profile.free_monthly_period_start IS DISTINCT FROM v_period THEN
        UPDATE public.user_profiles
        SET free_monthly_period_start = v_period,
            free_monthly_analyses_used = 0,
            standard_monthly_analysis_count = 0,
            monthly_docx_download_count = 0
        WHERE id = p_user_id;

        v_profile.free_monthly_period_start := v_period;
        v_profile.free_monthly_analyses_used := 0;
        v_profile.standard_monthly_analysis_count := 0;
        v_profile.monthly_docx_download_count := 0;
    END IF;

    v_plan := COALESCE(v_profile.subscription_plan_code, 'free');
    v_expiration := v_profile.subscription_expires_at;

    IF COALESCE(v_profile.is_enterprise, FALSE)
       AND (
           v_profile.enterprise_expires_at IS NULL
           OR v_profile.enterprise_expires_at > v_now
       ) THEN
        v_plan := 'enterprise';
        v_expiration := v_profile.enterprise_expires_at;
    ELSIF COALESCE(v_profile.is_lifetime, FALSE) THEN
        v_plan := 'legacy_lifetime';
        v_expiration := NULL;
    ELSIF v_plan = 'free'
          AND COALESCE(v_profile.is_pro_subscriber, FALSE)
          AND (
              v_profile.subscription_expires_at IS NULL
              OR v_profile.subscription_expires_at > v_now
          ) THEN
        v_plan := 'standard';
        v_expiration := v_profile.subscription_expires_at;
    ELSIF v_plan = 'free'
          AND (
              COALESCE(v_profile.is_pro, FALSE)
          )
          AND (
              v_profile.pro_expires_at IS NULL
              OR v_profile.pro_expires_at > v_now
          ) THEN
        v_plan := 'legacy_unlimited';
        v_expiration := v_profile.pro_expires_at;
    END IF;

    IF v_plan IN ('std_1m', 'std_3m', 'std_6m', 'std_12m') THEN
        v_plan := 'standard';
    END IF;

    IF v_plan <> 'free'
       AND v_expiration IS NOT NULL
       AND v_expiration <= v_now THEN
        v_plan := 'free';

        UPDATE public.user_profiles
        SET subscription_plan_code = 'free',
            is_pro_subscriber = FALSE
        WHERE id = p_user_id;
    END IF;

    IF v_plan = 'enterprise' THEN
        RETURN jsonb_build_object(
            'allowed', TRUE,
            'plan', 'enterprise',
            'period', v_period,
            'remaining', NULL
        );
    END IF;

    IF v_plan = 'legacy_unlimited' THEN
        RETURN jsonb_build_object(
            'allowed', TRUE,
            'plan', 'legacy_unlimited',
            'period', v_period,
            'remaining', NULL
        );
    END IF;

    IF v_plan = 'legacy_lifetime' THEN
        IF p_action = 'docx' THEN
            RETURN jsonb_build_object(
                'allowed', TRUE,
                'plan', 'legacy_unlimited',
                'period', v_period,
                'remaining', NULL
            );
        END IF;

        IF v_profile.usage_reset_at <= v_now THEN
            UPDATE public.user_profiles
            SET monthly_usage_count = 0,
                usage_reset_at = v_now + INTERVAL '30 days'
            WHERE id = p_user_id
            RETURNING usage_reset_at INTO v_profile.usage_reset_at;
            v_profile.monthly_usage_count := 0;
        END IF;

        SELECT CASE WHEN v_profile.account_type = 'business'
            THEN lifetime_cap_business ELSE lifetime_cap_individual END
        INTO v_cap
        FROM public.app_promo_config
        WHERE id = 1;
        v_cap := COALESCE(v_cap, CASE
            WHEN v_profile.account_type = 'business' THEN 20 ELSE 10 END);
        v_used := v_profile.monthly_usage_count;
        IF v_used >= v_cap THEN
            RETURN jsonb_build_object('allowed', FALSE, 'reason', 'quota_exceeded');
        END IF;

        UPDATE public.user_profiles
        SET monthly_usage_count = monthly_usage_count + 1
        WHERE id = p_user_id;

        INSERT INTO public.quota_reservations (user_id, action, plan, period)
        VALUES (p_user_id, p_action, 'legacy_lifetime',
                (v_profile.usage_reset_at AT TIME ZONE 'UTC')::DATE)
        RETURNING id INTO v_reservation_id;

        RETURN jsonb_build_object(
            'allowed', TRUE,
            'plan', 'legacy_lifetime',
            'period', (v_profile.usage_reset_at AT TIME ZONE 'UTC')::DATE,
            'reservation_id', v_reservation_id,
            'remaining', v_cap - v_used - 1
        );
    END IF;

    IF v_plan = 'standard' THEN
        v_cap := CASE
            WHEN COALESCE(v_profile.account_type, '') = 'business'
            THEN 20
            ELSE 10
        END;

        IF p_action = 'analysis' THEN
            v_used := COALESCE(v_profile.standard_monthly_analysis_count, 0);

            IF v_used >= v_cap THEN
                RETURN jsonb_build_object(
                    'allowed', FALSE,
                    'reason', 'quota_exceeded'
                );
            END IF;

            UPDATE public.user_profiles
            SET standard_monthly_analysis_count = standard_monthly_analysis_count + 1
            WHERE id = p_user_id;

            INSERT INTO public.quota_reservations (user_id, action, plan, period)
            VALUES (p_user_id, p_action, 'standard', v_period)
            RETURNING id INTO v_reservation_id;

            RETURN jsonb_build_object(
                'allowed', TRUE,
                'plan', 'standard',
                'period', v_period,
                'reservation_id', v_reservation_id,
                'remaining', v_cap - v_used - 1
            );
        END IF;

        v_used := COALESCE(v_profile.monthly_docx_download_count, 0);

        IF v_used >= v_cap THEN
            RETURN jsonb_build_object(
                'allowed', FALSE,
                'reason', 'quota_exceeded'
            );
        END IF;

        UPDATE public.user_profiles
        SET monthly_docx_download_count =
            monthly_docx_download_count + 1
        WHERE id = p_user_id;

        INSERT INTO public.quota_reservations (user_id, action, plan, period)
        VALUES (p_user_id, p_action, 'standard', v_period)
        RETURNING id INTO v_reservation_id;

        RETURN jsonb_build_object(
            'allowed', TRUE,
            'plan', 'standard',
            'period', v_period,
            'reservation_id', v_reservation_id,
            'remaining', v_cap - v_used - 1
        );
    END IF;

    IF p_action = 'analysis' THEN
        v_used := COALESCE(v_profile.free_monthly_analyses_used, 0);

        IF v_used >= 5 THEN
            IF v_profile.paid_credits > 0 THEN
                UPDATE public.user_profiles
                SET paid_credits = paid_credits - 1
                WHERE id = p_user_id;

                INSERT INTO public.quota_reservations (user_id, action, plan, period)
                VALUES (p_user_id, p_action, 'legacy_credit', v_period)
                RETURNING id INTO v_reservation_id;

                RETURN jsonb_build_object(
                    'allowed', TRUE,
                    'plan', 'legacy_credit',
                    'period', v_period,
                    'reservation_id', v_reservation_id,
                    'remaining', v_profile.paid_credits - 1
                );
            END IF;

            RETURN jsonb_build_object(
                'allowed', FALSE,
                'reason', 'quota_exceeded'
            );
        END IF;

        UPDATE public.user_profiles
        SET free_monthly_analyses_used =
            free_monthly_analyses_used + 1
        WHERE id = p_user_id;

        INSERT INTO public.quota_reservations (user_id, action, plan, period)
        VALUES (p_user_id, p_action, 'free', v_period)
        RETURNING id INTO v_reservation_id;

        RETURN jsonb_build_object(
            'allowed', TRUE,
            'plan', 'free',
            'period', v_period,
            'reservation_id', v_reservation_id,
            'remaining', 4 - v_used
        );
    END IF;

    v_used := COALESCE(v_profile.docx_credits, 0);

    SELECT count(*) INTO v_available
    FROM (
        SELECT 1 FROM public.revenuecat_docx_purchases
        WHERE user_id = p_user_id AND tracked_credit
          AND used_reservation_id IS NULL AND refunded_at IS NULL
        UNION ALL
        SELECT 1 FROM public.stripe_docx_purchases
        WHERE user_id = p_user_id AND credit_granted AND refund_tracking_ready
          AND used_reservation_id IS NULL AND refunded_at IS NULL
    ) AS tracked_purchases;
    IF v_available > v_used THEN
        RETURN jsonb_build_object('allowed', FALSE, 'reason', 'docx_integrity_error');
    END IF;

    IF v_used <= 0 THEN
        RETURN jsonb_build_object(
            'allowed', FALSE,
            'reason', 'docx_payment_required'
        );
    END IF;

    UPDATE public.user_profiles
    SET docx_credits = docx_credits - 1
    WHERE id = p_user_id;

    INSERT INTO public.quota_reservations (user_id, action, plan, period)
    VALUES (p_user_id, p_action, 'free', v_period)
    RETURNING id INTO v_reservation_id;

    SELECT source, purchase_id, environment, store, transaction_id
    INTO v_credit_source, v_purchase_id, v_environment, v_store, v_transaction_id
    FROM (
        SELECT
            'stripe'::TEXT AS source,
            created_at,
            session_id AS purchase_id,
            NULL::TEXT AS environment,
            NULL::TEXT AS store,
            NULL::TEXT AS transaction_id
        FROM public.stripe_docx_purchases
        WHERE user_id = p_user_id AND credit_granted
          AND refund_tracking_ready
          AND used_reservation_id IS NULL AND refunded_at IS NULL
        UNION ALL
        SELECT
            'revenuecat'::TEXT AS source,
            created_at,
            transaction_id AS purchase_id,
            environment,
            store,
            transaction_id
        FROM public.revenuecat_docx_purchases
        WHERE user_id = p_user_id AND tracked_credit
          AND used_reservation_id IS NULL AND refunded_at IS NULL
    ) AS available_purchases
    ORDER BY created_at, source, purchase_id
    LIMIT 1;

    IF v_credit_source = 'stripe' THEN
        UPDATE public.stripe_docx_purchases
        SET used_reservation_id = v_reservation_id
        WHERE session_id = v_purchase_id;
    ELSIF v_credit_source = 'revenuecat' THEN
        UPDATE public.revenuecat_docx_purchases
        SET used_reservation_id = v_reservation_id
        WHERE environment = v_environment
          AND store = v_store
          AND transaction_id = v_transaction_id;
    END IF;

    RETURN jsonb_build_object(
        'allowed', TRUE,
        'plan', 'free',
        'period', v_period,
        'reservation_id', v_reservation_id,
        'remaining', v_used - 1
    );
END;
$function$;

DROP FUNCTION IF EXISTS public.release_quota(UUID, TEXT, TEXT, DATE);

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

    RETURN v_result || jsonb_build_object(
        'expires_at',
        v_expires_at
    );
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

REVOKE ALL ON FUNCTION public.consume_quota(UUID, TEXT)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.record_revenuecat_docx_purchase(UUID, TEXT, TEXT, TEXT, TEXT)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.queue_revenuecat_reconciliation(TEXT, TEXT, JSONB)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.resolve_docx_reconciliation_without_balance_change(TEXT, TEXT, TEXT)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.queue_stripe_enterprise_reconciliation(TEXT, TEXT, JSONB)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.refund_unused_revenuecat_docx(TEXT, UUID)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.restore_reversed_revenuecat_docx(TEXT, UUID)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.sync_revenuecat_standard(UUID, BIGINT, TEXT, TIMESTAMPTZ)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.release_quota(UUID, TEXT, TEXT, DATE, UUID)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.release_expired_docx_draft_reservations(UUID)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.reserve_docx_draft(UUID)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.complete_docx_reservation(UUID, UUID)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.consume_quota(UUID, TEXT)
TO service_role;

GRANT EXECUTE ON FUNCTION public.record_revenuecat_docx_purchase(UUID, TEXT, TEXT, TEXT, TEXT)
TO service_role;

GRANT EXECUTE ON FUNCTION public.queue_revenuecat_reconciliation(TEXT, TEXT, JSONB)
TO service_role;

GRANT EXECUTE ON FUNCTION public.resolve_docx_reconciliation_without_balance_change(TEXT, TEXT, TEXT)
TO service_role;

GRANT EXECUTE ON FUNCTION public.queue_stripe_enterprise_reconciliation(TEXT, TEXT, JSONB)
TO service_role;

GRANT EXECUTE ON FUNCTION public.refund_unused_revenuecat_docx(TEXT, UUID)
TO service_role;

GRANT EXECUTE ON FUNCTION public.restore_reversed_revenuecat_docx(TEXT, UUID)
TO service_role;

GRANT EXECUTE ON FUNCTION public.sync_revenuecat_standard(UUID, BIGINT, TEXT, TIMESTAMPTZ)
TO service_role;

GRANT EXECUTE ON FUNCTION public.release_quota(UUID, TEXT, TEXT, DATE, UUID)
TO service_role;

GRANT EXECUTE ON FUNCTION public.release_expired_docx_draft_reservations(UUID)
TO service_role;

GRANT EXECUTE ON FUNCTION public.reserve_docx_draft(UUID)
TO service_role;

GRANT EXECUTE ON FUNCTION public.complete_docx_reservation(UUID, UUID)
TO service_role;
