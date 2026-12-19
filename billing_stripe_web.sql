-- Płatności webowe Stripe: abonament Standard i pojedyncze pobranie DOCX.
-- Zastosuj najpierw zaktualizowany billing_quota.sql, a następnie tę migrację.
-- Historyczne zakupy Stripe pozostają bez refund_tracking_ready i wymagają
-- ręcznego uzgodnienia zwrotów.

ALTER TABLE public.user_profiles
ADD COLUMN IF NOT EXISTS stripe_customer_id TEXT;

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

CREATE TABLE IF NOT EXISTS public.stripe_docx_refunds (
    refund_id TEXT PRIMARY KEY,
    payment_intent_id TEXT,
    charge_id TEXT,
    amount INT NOT NULL,
    currency TEXT NOT NULL,
    status TEXT NOT NULL,
    event_id TEXT NOT NULL UNIQUE,
    event_created BIGINT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.stripe_docx_refunds ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stripe_docx_refunds
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.stripe_docx_refunds TO service_role;

CREATE TABLE IF NOT EXISTS public.stripe_docx_reconciliation_queue (
    event_id TEXT PRIMARY KEY,
    event_type TEXT NOT NULL,
    details JSONB NOT NULL,
    reason TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_at TIMESTAMPTZ,
    resolution_action TEXT,
    resolution_note TEXT,
    resolved_by TEXT
);

ALTER TABLE public.stripe_docx_reconciliation_queue
ADD COLUMN IF NOT EXISTS reason TEXT,
ADD COLUMN IF NOT EXISTS resolution_action TEXT,
ADD COLUMN IF NOT EXISTS resolution_note TEXT,
ADD COLUMN IF NOT EXISTS resolved_by TEXT;

ALTER TABLE public.stripe_docx_reconciliation_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stripe_docx_reconciliation_queue
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.stripe_docx_reconciliation_queue
TO service_role;

DROP FUNCTION IF EXISTS public.record_stripe_docx_purchase(UUID, TEXT);
CREATE OR REPLACE FUNCTION public.record_stripe_docx_purchase(
    p_user_id UUID,
    p_session_id TEXT,
    p_payment_intent_id TEXT,
    p_amount_total INT,
    p_currency TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_purchase public.stripe_docx_purchases%ROWTYPE;
    v_succeeded BIGINT;
    v_latest_refund_event TEXT;
    v_credits INT;
    v_available BIGINT;
    v_existing BOOLEAN := FALSE;
BEGIN
    IF p_user_id IS NULL
       OR p_session_id IS NULL OR btrim(p_session_id) = ''
       OR p_payment_intent_id IS NULL OR btrim(p_payment_intent_id) = ''
       OR p_amount_total IS NULL OR p_amount_total <> 200
       OR p_currency IS NULL OR lower(p_currency) <> 'pln' THEN
        RETURN 'invalid';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_payment_intent_id, 0));
    PERFORM 1 FROM public.user_profiles WHERE id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'profile_not_found';
    END IF;

    SELECT * INTO v_purchase
    FROM public.stripe_docx_purchases
    WHERE session_id = p_session_id
    FOR UPDATE;
    v_existing := FOUND;

    IF v_existing AND (
        v_purchase.session_id <> p_session_id
        OR v_purchase.user_id <> p_user_id
        OR (v_purchase.payment_intent_id IS NOT NULL
            AND v_purchase.payment_intent_id <> p_payment_intent_id)
        OR (v_purchase.amount_total IS NOT NULL
            AND v_purchase.amount_total <> p_amount_total)
        OR (v_purchase.currency IS NOT NULL
            AND lower(v_purchase.currency) <> lower(p_currency))
    ) THEN
        RETURN 'conflict';
    END IF;

    IF v_existing THEN
        PERFORM 1 FROM public.stripe_docx_purchases
        WHERE payment_intent_id = p_payment_intent_id
          AND session_id <> p_session_id;
        IF FOUND THEN
            RETURN 'conflict';
        END IF;
    END IF;

    IF NOT v_existing THEN
        PERFORM 1 FROM public.stripe_docx_purchases
        WHERE payment_intent_id = p_payment_intent_id;
        IF FOUND THEN
            RETURN 'conflict';
        END IF;

        INSERT INTO public.stripe_docx_purchases (
            session_id, user_id, payment_intent_id, amount_total, currency,
            credit_granted, refund_tracking_ready
        )
        VALUES (
            p_session_id, p_user_id, p_payment_intent_id, p_amount_total,
            lower(p_currency), FALSE, TRUE
        )
        ON CONFLICT DO NOTHING;

        SELECT * INTO v_purchase
        FROM public.stripe_docx_purchases
        WHERE session_id = p_session_id
        FOR UPDATE;

        IF NOT FOUND OR v_purchase.session_id <> p_session_id
           OR v_purchase.user_id <> p_user_id
           OR (v_purchase.payment_intent_id IS NOT NULL
               AND v_purchase.payment_intent_id <> p_payment_intent_id) THEN
            RETURN 'conflict';
        END IF;
    END IF;

    UPDATE public.stripe_docx_purchases
    SET payment_intent_id = p_payment_intent_id,
        amount_total = p_amount_total,
        currency = lower(p_currency)
    WHERE session_id = p_session_id;

    IF EXISTS (
        SELECT 1 FROM public.stripe_docx_refunds
        WHERE payment_intent_id = p_payment_intent_id
          AND lower(currency) <> lower(p_currency)
    ) THEN
        RETURN 'pending_reconciliation';
    END IF;

    SELECT COALESCE(SUM(amount), 0) INTO v_succeeded
    FROM public.stripe_docx_refunds
    WHERE payment_intent_id = p_payment_intent_id
      AND status = 'succeeded' AND lower(currency) = lower(p_currency);

    UPDATE public.stripe_docx_reconciliation_queue AS q
    SET resolved_at = COALESCE(resolved_at, NOW()),
        resolution_action = 'refund_failed_no_balance_change',
        reason = NULL
    WHERE q.details->>'payment_intent_id' = p_payment_intent_id
      AND EXISTS (
          SELECT 1 FROM public.stripe_docx_refunds r
          WHERE r.payment_intent_id = p_payment_intent_id
            AND r.refund_id = q.details->>'refund_id'
            AND r.status IN ('failed', 'canceled')
      );

    IF v_succeeded = p_amount_total THEN
        IF v_purchase.used_reservation_id IS NOT NULL THEN
            RETURN 'pending_reconciliation';
        END IF;
        IF NOT v_purchase.refund_tracking_ready THEN
            RETURN 'pending_reconciliation';
        END IF;
        SELECT docx_credits INTO v_credits FROM public.user_profiles
        WHERE id = p_user_id FOR UPDATE;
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
        IF v_purchase.credit_granted AND (
            v_credits < v_available OR v_credits <= 0
        ) THEN
            RETURN 'pending_reconciliation';
        END IF;

        SELECT event_id INTO v_latest_refund_event
        FROM public.stripe_docx_refunds
        WHERE payment_intent_id = p_payment_intent_id AND status = 'succeeded'
        ORDER BY event_created DESC, refund_id DESC
        LIMIT 1;

        IF v_purchase.credit_granted THEN
            UPDATE public.user_profiles
            SET docx_credits = docx_credits - 1
            WHERE id = p_user_id;
        END IF;
        UPDATE public.stripe_docx_purchases
        SET credit_granted = FALSE,
            refunded_at = COALESCE(refunded_at, NOW()),
            refund_event_id = COALESCE(v_latest_refund_event, refund_event_id)
        WHERE session_id = p_session_id;
        UPDATE public.stripe_docx_reconciliation_queue
        SET resolved_at = COALESCE(resolved_at, NOW()),
            resolution_action = 'automatic_unused_credit_revocation',
            reason = NULL
        WHERE details->>'payment_intent_id' = p_payment_intent_id
          AND event_type IN ('refund.created', 'refund.updated', 'refund.failed');
        RETURN 'refunded';
    END IF;

    IF v_succeeded > 0 THEN
        RETURN 'pending_reconciliation';
    END IF;

    IF NOT v_purchase.credit_granted THEN
        UPDATE public.user_profiles
        SET docx_credits = docx_credits + 1
        WHERE id = p_user_id;
        UPDATE public.stripe_docx_purchases
        SET credit_granted = TRUE, refunded_at = NULL, refund_event_id = NULL
        WHERE session_id = p_session_id;
        RETURN 'applied';
    END IF;

    RETURN 'duplicate';
END;
$function$;

CREATE OR REPLACE FUNCTION public.queue_stripe_docx_reconciliation(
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
    v_item public.stripe_docx_reconciliation_queue%ROWTYPE;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_event_type IS NULL OR p_event_type NOT IN (
           'checkout.session.completed',
           'checkout.session.async_payment_succeeded',
           'refund.created',
           'refund.updated',
           'refund.failed'
       )
       OR p_details IS NULL OR jsonb_typeof(p_details) <> 'object' THEN
        RETURN 'invalid';
    END IF;

    INSERT INTO public.stripe_docx_reconciliation_queue (
        event_id, event_type, details, reason
    )
    VALUES (p_event_id, p_event_type, p_details, p_details->>'reason')
    ON CONFLICT (event_id) DO NOTHING;
    IF FOUND THEN
        RETURN 'queued';
    END IF;

    SELECT * INTO v_item
    FROM public.stripe_docx_reconciliation_queue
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

CREATE OR REPLACE FUNCTION public.resolve_stripe_docx_reconciliation_without_balance_change(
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
    v_item public.stripe_docx_reconciliation_queue%ROWTYPE;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_operator IS NULL OR length(btrim(p_operator)) < 2
       OR p_note IS NULL OR length(btrim(p_note)) < 10 THEN
        RETURN 'invalid';
    END IF;

    SELECT * INTO v_item
    FROM public.stripe_docx_reconciliation_queue
    WHERE event_id = p_event_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN 'not_found';
    END IF;
    IF v_item.resolved_at IS NOT NULL THEN
        RETURN 'already_resolved';
    END IF;

    UPDATE public.stripe_docx_reconciliation_queue
    SET resolved_at = NOW(),
        resolution_action = 'manual_no_balance_change',
        resolution_note = btrim(p_note),
        resolved_by = btrim(p_operator)
    WHERE event_id = p_event_id;
    RETURN 'resolved';
END;
$function$;

CREATE OR REPLACE FUNCTION public.reconcile_stripe_docx_refund(
    p_event_id TEXT,
    p_event_type TEXT,
    p_refund_id TEXT,
    p_payment_intent_id TEXT,
    p_charge_id TEXT,
    p_amount INT,
    p_currency TEXT,
    p_status TEXT,
    p_event_created BIGINT,
    p_details JSONB
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_queue public.stripe_docx_reconciliation_queue%ROWTYPE;
    v_purchase public.stripe_docx_purchases%ROWTYPE;
    v_status TEXT;
    v_succeeded BIGINT;
    v_pending BIGINT;
    v_credits INT;
    v_available BIGINT;
    v_refund_event_id TEXT;
BEGIN
    IF p_event_id IS NULL OR btrim(p_event_id) = ''
       OR p_event_type IS NULL OR p_event_type NOT IN (
           'refund.created', 'refund.updated', 'refund.failed'
       )
       OR p_details IS NULL OR jsonb_typeof(p_details) <> 'object' THEN
        RETURN 'invalid';
    END IF;

    INSERT INTO public.stripe_docx_reconciliation_queue (
        event_id, event_type, details
    )
    VALUES (p_event_id, p_event_type, p_details)
    ON CONFLICT (event_id) DO NOTHING;
    IF NOT FOUND THEN
        SELECT * INTO v_queue
        FROM public.stripe_docx_reconciliation_queue
        WHERE event_id = p_event_id
        FOR UPDATE;
        IF v_queue.event_type <> p_event_type OR v_queue.details <> p_details THEN
            RETURN 'conflict';
        END IF;
        IF v_queue.resolved_at IS NOT NULL THEN
            RETURN 'resolved';
        END IF;
    END IF;

    IF p_refund_id IS NULL OR btrim(p_refund_id) = ''
       OR p_payment_intent_id IS NULL OR btrim(p_payment_intent_id) = ''
       OR p_amount IS NULL OR p_amount <= 0
       OR p_currency IS NULL OR btrim(p_currency) = ''
       OR p_status IS NULL OR lower(p_status) NOT IN (
           'pending', 'requires_action', 'succeeded', 'failed', 'canceled'
       )
       OR p_event_created IS NULL
       OR (p_event_type = 'refund.failed' AND lower(p_status) <> 'failed') THEN
        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'invalid_or_incomplete_refund_fields'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_payment_intent_id, 0));
    INSERT INTO public.stripe_docx_refunds (
        refund_id, payment_intent_id, charge_id, amount, currency, status,
        event_id, event_created
    )
    VALUES (
        p_refund_id, p_payment_intent_id, p_charge_id, p_amount,
        lower(p_currency), lower(p_status), p_event_id, p_event_created
    )
    ON CONFLICT (refund_id) DO UPDATE
    SET payment_intent_id = EXCLUDED.payment_intent_id,
        charge_id = EXCLUDED.charge_id,
        amount = EXCLUDED.amount,
        currency = EXCLUDED.currency,
        status = EXCLUDED.status,
        event_id = EXCLUDED.event_id,
        event_created = EXCLUDED.event_created,
        updated_at = NOW()
    WHERE EXCLUDED.event_created >= public.stripe_docx_refunds.event_created
      AND (
          public.stripe_docx_refunds.status IN ('pending', 'requires_action')
          OR EXCLUDED.status <> 'pending'
      );

    SELECT status INTO v_status
    FROM public.stripe_docx_refunds
    WHERE refund_id = p_refund_id;
    SELECT * INTO v_purchase
    FROM public.stripe_docx_purchases
    WHERE payment_intent_id = p_payment_intent_id;

    IF NOT FOUND THEN
        IF v_status IN ('pending', 'requires_action') THEN
            UPDATE public.stripe_docx_reconciliation_queue
            SET resolved_at = NOW(),
                resolution_action = 'refund_pending'
            WHERE event_id = p_event_id;
            RETURN 'pending';
        END IF;
        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'no_matching_docx_purchase'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    PERFORM 1 FROM public.user_profiles
    WHERE id = v_purchase.user_id
    FOR UPDATE;
    IF NOT FOUND THEN
        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'purchase_profile_missing'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    PERFORM public.release_expired_docx_draft_reservations(v_purchase.user_id);
    SELECT * INTO v_purchase
    FROM public.stripe_docx_purchases
    WHERE payment_intent_id = p_payment_intent_id
    FOR UPDATE;
    IF NOT FOUND THEN
        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'purchase_disappeared_during_reconciliation'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    IF NOT v_purchase.refund_tracking_ready
       OR v_purchase.amount_total IS NULL
       OR v_purchase.currency IS NULL
       OR lower(v_purchase.currency) <> lower(p_currency)
       OR EXISTS (
           SELECT 1 FROM public.stripe_docx_refunds
           WHERE payment_intent_id = p_payment_intent_id
             AND status = 'succeeded'
             AND lower(currency) <> lower(v_purchase.currency)
       ) THEN
        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'purchase_amount_or_currency_missing'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    SELECT COALESCE(SUM(amount), 0) INTO v_succeeded
    FROM public.stripe_docx_refunds
    WHERE payment_intent_id = p_payment_intent_id
      AND status = 'succeeded' AND lower(currency) = lower(v_purchase.currency);
    SELECT count(*) INTO v_pending
    FROM public.stripe_docx_refunds
    WHERE payment_intent_id = p_payment_intent_id
      AND status IN ('pending', 'requires_action');

    IF v_status IN ('pending', 'requires_action') THEN
        UPDATE public.stripe_docx_reconciliation_queue
        SET resolved_at = NOW(),
            resolution_action = 'refund_pending'
        WHERE event_id = p_event_id;
        RETURN 'pending';
    END IF;

    IF v_status IN ('failed', 'canceled') THEN
        IF v_purchase.refunded_at IS NOT NULL AND NOT v_purchase.credit_granted THEN
            IF v_purchase.used_reservation_id IS NOT NULL
               OR v_succeeded >= v_purchase.amount_total
               OR v_pending > 0 THEN
                UPDATE public.stripe_docx_reconciliation_queue
                SET reason = 'failed_refund_requires_manual_review'
                WHERE event_id = p_event_id;
                RETURN 'manual';
            END IF;
            UPDATE public.user_profiles
            SET docx_credits = docx_credits + 1
            WHERE id = v_purchase.user_id;
            UPDATE public.stripe_docx_purchases
            SET credit_granted = TRUE, refunded_at = NULL, refund_event_id = NULL
            WHERE session_id = v_purchase.session_id;
            UPDATE public.stripe_docx_reconciliation_queue
            SET resolved_at = NOW(),
                resolution_action = 'automatic_credit_restoration_after_failed_refund',
                reason = NULL
            WHERE details->>'payment_intent_id' = p_payment_intent_id
              AND event_type IN ('refund.created', 'refund.updated', 'refund.failed');
            RETURN 'restored';
        END IF;

        IF NOT v_purchase.credit_granted
           AND v_succeeded = 0 AND v_pending = 0 THEN
            UPDATE public.user_profiles
            SET docx_credits = docx_credits + 1
            WHERE id = v_purchase.user_id;
            UPDATE public.stripe_docx_purchases
            SET credit_granted = TRUE, refunded_at = NULL, refund_event_id = NULL
            WHERE session_id = v_purchase.session_id;
            UPDATE public.stripe_docx_reconciliation_queue
            SET resolved_at = NOW(),
                resolution_action = 'automatic_credit_granted_after_failed_refund',
                reason = NULL
            WHERE details->>'payment_intent_id' = p_payment_intent_id
              AND event_type IN ('refund.created', 'refund.updated', 'refund.failed');
            RETURN 'restored';
        END IF;

        IF v_purchase.credit_granted THEN
            IF v_succeeded = 0 THEN
                UPDATE public.stripe_docx_reconciliation_queue
                SET resolved_at = COALESCE(resolved_at, NOW()),
                    resolution_action = 'refund_failed_no_balance_change',
                    reason = NULL
                WHERE details->>'payment_intent_id' = p_payment_intent_id
                  AND event_type IN ('refund.created', 'refund.updated', 'refund.failed');
                RETURN 'resolved';
            END IF;
            UPDATE public.stripe_docx_reconciliation_queue
            SET resolved_at = NOW(),
                resolution_action = 'refund_failed_no_balance_change',
                reason = NULL
            WHERE details->>'payment_intent_id' = p_payment_intent_id
              AND details->>'refund_id' = p_refund_id;
            RETURN 'resolved';
        END IF;

        UPDATE public.stripe_docx_reconciliation_queue
        SET reason = 'failed_refund_requires_manual_review'
        WHERE event_id = p_event_id;
        RETURN 'manual';
    END IF;

    IF v_status = 'succeeded' THEN
        IF v_succeeded <> v_purchase.amount_total THEN
            UPDATE public.stripe_docx_reconciliation_queue
            SET reason = 'partial_or_excess_refund'
            WHERE event_id = p_event_id;
            RETURN 'manual';
        END IF;
        IF v_purchase.used_reservation_id IS NOT NULL THEN
            UPDATE public.stripe_docx_reconciliation_queue
            SET reason = 'docx_credit_already_used'
            WHERE event_id = p_event_id;
            RETURN 'manual';
        END IF;

        IF v_purchase.credit_granted THEN
            SELECT docx_credits INTO v_credits
            FROM public.user_profiles
            WHERE id = v_purchase.user_id
            FOR UPDATE;
            SELECT count(*) INTO v_available
            FROM (
                SELECT 1 FROM public.revenuecat_docx_purchases
                WHERE user_id = v_purchase.user_id AND tracked_credit
                  AND used_reservation_id IS NULL AND refunded_at IS NULL
                UNION ALL
                SELECT 1 FROM public.stripe_docx_purchases
                WHERE user_id = v_purchase.user_id AND credit_granted
                  AND refund_tracking_ready
                  AND used_reservation_id IS NULL AND refunded_at IS NULL
            ) AS tracked_purchases;
            IF v_credits IS NULL OR v_credits < v_available OR v_credits <= 0 THEN
                UPDATE public.stripe_docx_reconciliation_queue
                SET reason = 'credit_balance_requires_manual_review'
                WHERE event_id = p_event_id;
                RETURN 'manual';
            END IF;
            UPDATE public.user_profiles
            SET docx_credits = docx_credits - 1
            WHERE id = v_purchase.user_id;
        END IF;

        SELECT event_id INTO v_refund_event_id
        FROM public.stripe_docx_refunds
        WHERE payment_intent_id = p_payment_intent_id AND status = 'succeeded'
        ORDER BY event_created DESC, refund_id DESC
        LIMIT 1;
        UPDATE public.stripe_docx_purchases
        SET credit_granted = FALSE,
            refunded_at = COALESCE(refunded_at, NOW()),
            refund_event_id = COALESCE(v_refund_event_id, p_event_id)
        WHERE session_id = v_purchase.session_id;
        UPDATE public.stripe_docx_reconciliation_queue
        SET resolved_at = COALESCE(resolved_at, NOW()),
            resolution_action = 'automatic_unused_credit_revocation',
            reason = NULL
        WHERE details->>'payment_intent_id' = p_payment_intent_id
          AND event_type IN ('refund.created', 'refund.updated', 'refund.failed');
        RETURN 'applied';
    END IF;

    UPDATE public.stripe_docx_reconciliation_queue
    SET reason = 'unsupported_refund_status'
    WHERE event_id = p_event_id;
    RETURN 'manual';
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

REVOKE ALL ON FUNCTION public.record_stripe_docx_purchase(UUID, TEXT, TEXT, INT, TEXT)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.queue_stripe_docx_reconciliation(TEXT, TEXT, JSONB)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.reconcile_stripe_docx_refund(
    TEXT, TEXT, TEXT, TEXT, TEXT, INT, TEXT, TEXT, BIGINT, JSONB
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.resolve_stripe_docx_reconciliation_without_balance_change(
    TEXT, TEXT, TEXT
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_stripe_standard(UUID, TEXT, TIMESTAMPTZ, TEXT)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_stripe_docx_purchase(UUID, TEXT, TEXT, INT, TEXT)
TO service_role;
GRANT EXECUTE ON FUNCTION public.queue_stripe_docx_reconciliation(TEXT, TEXT, JSONB)
TO service_role;
GRANT EXECUTE ON FUNCTION public.reconcile_stripe_docx_refund(
    TEXT, TEXT, TEXT, TEXT, TEXT, INT, TEXT, TEXT, BIGINT, JSONB
) TO service_role;
GRANT EXECUTE ON FUNCTION public.resolve_stripe_docx_reconciliation_without_balance_change(
    TEXT, TEXT, TEXT
) TO service_role;
GRANT EXECUTE ON FUNCTION public.sync_stripe_standard(UUID, TEXT, TIMESTAMPTZ, TEXT) TO service_role;
