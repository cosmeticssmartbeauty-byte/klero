import os
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from fastapi import HTTPException
import httpx

import billing
import main


class _Query:
    def __init__(self, data=None):
        self.data = data
        self.payload = None

    def upsert(self, payload, **_kwargs):
        self.payload = payload
        return self

    def select(self, _columns):
        return self

    def single(self):
        return self

    def execute(self):
        return SimpleNamespace(data=self.data)


class BillingAnalyticsTests(unittest.IsolatedAsyncioTestCase):
    async def test_stripe_reconciliation_list_requires_billing_admin_key(self):
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client") as database,
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get(
                    "/api/v1/admin/reconciliation/stripe-enterprise",
                    headers={"x-billing-admin-key": "wrong-secret"},
                )
        self.assertEqual(response.status_code, 401)
        database.assert_not_called()

    async def test_stripe_reconciliation_list_filters_and_paginates(self):
        rows = [
            {"event_id": "one", "event_type": "checkout.session.completed", "details": {}},
            {"event_id": "two", "event_type": "customer.subscription.deleted", "details": {}},
        ]
        query = MagicMock()
        query.select.return_value.is_.return_value.order.return_value.order.return_value.range.return_value.execute.return_value.data = rows
        database = MagicMock()
        database.table.return_value = query
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get(
                    "/api/v1/admin/reconciliation/stripe-enterprise?limit=1&offset=2",
                    headers={"x-billing-admin-key": "billing-secret"},
                )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {
            "items": rows[:1], "offset": 2, "limit": 1, "has_more": True
        })
        self.assertEqual(response.headers["cache-control"], "no-store")
        database.table.assert_called_once_with("stripe_enterprise_reconciliation_queue")
        query.select.return_value.is_.assert_called_once_with("resolved_at", "null")
        query.select.return_value.is_.return_value.order.return_value.order.return_value.range.assert_called_once_with(2, 3)

    async def test_stripe_reconciliation_database_failure_is_reported(self):
        database = MagicMock()
        database.table.side_effect = httpx.ConnectError("offline")
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get(
                    "/api/v1/admin/reconciliation/stripe-enterprise",
                    headers={"x-billing-admin-key": "billing-secret"},
                )
        self.assertEqual(response.status_code, 503)

    async def test_docx_refund_list_fails_closed_without_secret(self):
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", ""),
            patch.object(billing, "get_supabase_client") as database,
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get("/api/v1/admin/reconciliation/docx-refunds")
        self.assertEqual(response.status_code, 503)
        database.assert_not_called()

    async def test_docx_refund_list_requires_separate_secret(self):
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "ADMIN_STATS_SECRET", "stats-secret"),
            patch.object(billing, "get_supabase_client") as database,
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get(
                    "/api/v1/admin/reconciliation/docx-refunds",
                    headers={"x-billing-admin-key": "stats-secret"},
                )
        self.assertEqual(response.status_code, 401)
        database.assert_not_called()

    async def test_docx_refund_list_filters_resolved_and_paginates(self):
        rows = [
            {"event_id": "one", "event_type": "CANCELLATION", "details": {}},
            {"event_id": "two", "event_type": "REFUND_REVERSED", "details": {}},
            {"event_id": "three", "event_type": "CANCELLATION", "details": {}},
        ]
        query = MagicMock()
        query.select.return_value.is_.return_value.in_.return_value.order.return_value.order.return_value.range.return_value.execute.return_value.data = rows
        database = SimpleNamespace(table=lambda _name: query)
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.get(
                    "/api/v1/admin/reconciliation/docx-refunds?limit=2&offset=3",
                    headers={"x-billing-admin-key": "billing-secret"},
                )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {
            "items": rows[:2], "offset": 3, "limit": 2, "has_more": True
        })
        self.assertEqual(response.headers["cache-control"], "no-store")
        filtered = query.select.return_value.is_
        filtered.assert_called_once_with("resolved_at", "null")
        filtered.return_value.in_.assert_called_once_with(
            "event_type", ["CANCELLATION", "REFUND_REVERSED"]
        )
        filtered.return_value.in_.return_value.order.return_value.order.return_value.range.assert_called_once_with(3, 5)

    async def test_docx_refund_list_rejects_bad_limits_and_database_failures(self):
        query = MagicMock()
        query.select.return_value.is_.return_value.in_.return_value.order.return_value.order.return_value.range.return_value.execute.side_effect = httpx.ConnectError("offline")
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(table=lambda _name: query)),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                headers = {"x-billing-admin-key": "billing-secret"}
                invalid = await client.get("/api/v1/admin/reconciliation/docx-refunds?limit=101", headers=headers)
                failed = await client.get("/api/v1/admin/reconciliation/docx-refunds", headers=headers)
        self.assertEqual(invalid.status_code, 422)
        self.assertEqual(failed.status_code, 503)

    async def test_docx_case_resolution_requires_billing_admin_secret(self):
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client") as database,
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.post(
                    "/api/v1/admin/reconciliation/docx-refunds/refund-1/resolve",
                    json={"operator": "ops-1", "note": "Sprawdzone w panelu operatora."},
                    headers={"x-billing-admin-key": "wrong-secret"},
                )
        self.assertEqual(response.status_code, 401)
        database.assert_not_called()

    async def test_docx_case_resolution_records_operator_note_without_balance_change(self):
        rpc = MagicMock()
        rpc.execute.return_value.data = "resolved"
        database = SimpleNamespace(rpc=MagicMock(return_value=rpc))
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                response = await client.post(
                    "/api/v1/admin/reconciliation/docx-refunds/refund-1/resolve",
                    json={"operator": "  ops-1  ", "note": "  Potwierdzono zwrot i użycie pliku.  "},
                    headers={"x-billing-admin-key": "billing-secret"},
                )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"status": "resolved", "balance_changed": False})
        database.rpc.assert_called_once_with(
            "resolve_docx_reconciliation_without_balance_change",
            {
                "p_event_id": "refund-1",
                "p_operator": "ops-1",
                "p_note": "Potwierdzono zwrot i użycie pliku.",
            },
        )

    async def test_docx_case_resolution_rejects_blank_notes_and_reports_conflict(self):
        rpc = MagicMock()
        rpc.execute.return_value.data = "already_resolved"
        database = SimpleNamespace(rpc=MagicMock(return_value=rpc))
        transport = httpx.ASGITransport(app=main.app)
        with (
            patch.object(billing, "BILLING_RECONCILIATION_ADMIN_SECRET", "billing-secret"),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                headers = {"x-billing-admin-key": "billing-secret"}
                blank = await client.post(
                    "/api/v1/admin/reconciliation/docx-refunds/refund-1/resolve",
                    json={"operator": "  ", "note": "   "},
                    headers=headers,
                )
                conflict = await client.post(
                    "/api/v1/admin/reconciliation/docx-refunds/refund-1/resolve",
                    json={"operator": "ops-1", "note": "Sprawdzono poprzednio."},
                    headers=headers,
                )
        self.assertEqual(blank.status_code, 422)
        self.assertEqual(conflict.status_code, 409)

    async def test_kpi_endpoint_fails_closed_without_secret(self):
        with patch.object(billing, "ADMIN_STATS_SECRET", ""):
            with self.assertRaises(HTTPException) as error:
                await billing.get_investor_kpis(None)

        self.assertEqual(error.exception.status_code, 503)

    async def test_kpi_endpoint_returns_view_for_valid_secret(self):
        expected = {"registered_users_total": 3}
        query = _Query(expected)
        client = SimpleNamespace(table=lambda _name: query)
        with (
            patch.object(billing, "ADMIN_STATS_SECRET", "test-only-secret"),
            patch.object(billing, "get_supabase_client", return_value=client),
        ):
            result = await billing.get_investor_kpis("test-only-secret")

        self.assertEqual(result, expected)

    async def test_kpi_endpoint_rejects_an_invalid_secret(self):
        with patch.object(billing, "ADMIN_STATS_SECRET", "test-only-secret"):
            with self.assertRaises(HTTPException) as error:
                await billing.get_investor_kpis("wrong-secret")

        self.assertEqual(error.exception.status_code, 401)

    def test_business_event_upserts_a_non_identifying_source_key(self):
        query = _Query()
        client = SimpleNamespace(table=lambda _name: query)
        with patch.object(billing, "get_supabase_client", return_value=client):
            logged = billing.log_business_event(
                "analysis_completed",
                user_id="00000000-0000-0000-0000-000000000001",
                api_cost_pln=0.01,
            )

        self.assertTrue(logged)
        self.assertTrue(query.payload["source_key"])
        self.assertNotIn(
            "00000000-0000-0000-0000-000000000001",
            query.payload["source_key"],
        )

    def test_business_event_rejects_non_finite_amounts(self):
        with self.assertRaises(ValueError):
            billing.log_business_event(
                "analysis_completed",
                api_cost_pln=float("nan"),
            )

    def test_revenuecat_revenue_is_only_reported_in_pln(self):
        self.assertEqual(
            billing._revenuecat_amount_pln(
                {"currency": "PLN", "price_in_purchased_currency": 5.0}
            ),
            5.0,
        )
        self.assertIsNone(
            billing._revenuecat_amount_pln(
                {"currency": "USD", "price_in_purchased_currency": 5.0}
            )
        )

    def test_processed_billing_event_is_logged_once(self):
        rpc = _Query(True)
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with (
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "log_business_event") as log_event,
        ):
            applied = billing._apply_billing_event(
                provider="stripe",
                event_id="evt_test",
                user_id="00000000-0000-0000-0000-000000000001",
                analytics_event_name="purchase_completed",
                analytics_revenue_pln=5.0,
            )

        self.assertTrue(applied)
        log_event.assert_called_once()

    def test_gemini_cost_uses_configured_token_rates_and_fx(self):
        rates = {
            "GEMINI_INPUT_USD_PER_MILLION_TOKENS": "1",
            "GEMINI_OUTPUT_USD_PER_MILLION_TOKENS": "2",
            "USD_TO_PLN_RATE": "4",
        }
        with patch.dict(os.environ, rates):
            cost = main._estimate_gemini_cost_pln(1000, 500)

        self.assertEqual(cost, 0.008)


if __name__ == "__main__":
    unittest.main()
