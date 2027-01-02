CREATE TABLE IF NOT EXISTS public.analytics_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    source_key TEXT NOT NULL UNIQUE,
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    event_name TEXT NOT NULL,
    revenue_pln NUMERIC(14, 6),
    estimated_api_cost_pln NUMERIC(14, 6),
    is_recurring BOOLEAN NOT NULL DEFAULT FALSE,
    metadata JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT analytics_events_nonnegative_amounts CHECK (
        (revenue_pln IS NULL OR revenue_pln >= 0)
        AND (
            estimated_api_cost_pln IS NULL
            OR estimated_api_cost_pln >= 0
        )
    )
);

CREATE INDEX IF NOT EXISTS analytics_events_name_created_idx
    ON public.analytics_events (event_name, created_at DESC);

CREATE INDEX IF NOT EXISTS analytics_events_user_created_idx
    ON public.analytics_events (user_id, created_at DESC);

ALTER TABLE public.analytics_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.analytics_events FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.analytics_events TO service_role;

CREATE OR REPLACE FUNCTION public.capture_user_registration_analytics()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.analytics_events (
        source_key,
        user_id,
        event_name,
        metadata,
        created_at
    )
    VALUES (
        'signup:' || gen_random_uuid()::TEXT,
        NEW.id,
        'user_registered',
        jsonb_build_object(
            'account_type',
            COALESCE(NEW.raw_user_meta_data ->> 'account_type', 'individual')
        ),
        NEW.created_at
    );
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.capture_user_registration_analytics()
    FROM PUBLIC, anon, authenticated;

INSERT INTO public.analytics_events (
    source_key,
    user_id,
    event_name,
    metadata,
    created_at
)
SELECT
    'signup:' || gen_random_uuid()::TEXT,
    u.id,
    'user_registered',
    jsonb_build_object(
        'account_type',
        COALESCE(u.raw_user_meta_data ->> 'account_type', 'individual')
    ),
    u.created_at
FROM auth.users AS u
WHERE NOT EXISTS (
    SELECT 1
    FROM public.analytics_events AS event
    WHERE event.event_name = 'user_registered'
      AND event.user_id = u.id
);

DROP TRIGGER IF EXISTS on_auth_user_created_analytics ON auth.users;
CREATE TRIGGER on_auth_user_created_analytics
    AFTER INSERT ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION public.capture_user_registration_analytics();

CREATE OR REPLACE VIEW public.investor_kpi_dashboard
WITH (security_invoker = TRUE)
AS
WITH event_totals AS (
    SELECT
        COUNT(*) FILTER (
            WHERE event_name = 'user_registered'
        )::BIGINT AS registered_users_total,
        COUNT(DISTINCT user_id) FILTER (
            WHERE event_name = 'user_registered'
        )::BIGINT AS identifiable_registered_users,
        COUNT(DISTINCT user_id) FILTER (
            WHERE event_name = 'purchase_completed'
              AND revenue_pln > 0
        )::BIGINT AS paying_users,
        COUNT(*) FILTER (
            WHERE event_name = 'analysis_completed'
        )::BIGINT AS analysis_count_total,
        COUNT(DISTINCT user_id) FILTER (
            WHERE event_name = 'analysis_completed'
              AND created_at >= NOW() - INTERVAL '30 days'
        )::BIGINT AS active_users_30d,
        COALESCE(SUM(revenue_pln), 0)::NUMERIC(14, 2)
            AS revenue_pln_total,
        COALESCE(
            SUM(revenue_pln) FILTER (
                WHERE is_recurring
                  AND created_at >= NOW() - INTERVAL '35 days'
            ),
            0
        )::NUMERIC(14, 2) AS mrr_pln,
        SUM(estimated_api_cost_pln)::NUMERIC(14, 6)
            AS estimated_api_cost_pln,
        COUNT(*) FILTER (
            WHERE event_name = 'analysis_completed'
              AND estimated_api_cost_pln IS NULL
        )::BIGINT AS analyses_without_cost_count,
        COUNT(*) FILTER (
            WHERE event_name = 'purchase_completed'
              AND revenue_pln IS NULL
        )::BIGINT AS purchases_without_pln_count
    FROM public.analytics_events
)
SELECT
    event_totals.registered_users_total,
    event_totals.identifiable_registered_users AS active_users,
    event_totals.analysis_count_total,
    event_totals.active_users_30d,
    CASE
        WHEN event_totals.identifiable_registered_users = 0 THEN 0::NUMERIC
        ELSE ROUND(
            event_totals.paying_users * 100.0
                / event_totals.identifiable_registered_users,
            2
        )
    END AS conversion_rate_percent,
    event_totals.revenue_pln_total,
    event_totals.mrr_pln,
    event_totals.estimated_api_cost_pln,
    event_totals.analyses_without_cost_count,
    event_totals.purchases_without_pln_count
FROM event_totals;

REVOKE ALL ON TABLE public.investor_kpi_dashboard
    FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.investor_kpi_dashboard TO service_role;
