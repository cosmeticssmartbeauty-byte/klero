import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

import billing


app = FastAPI()
app.include_router(billing.billing_router)


class AccountDeletionTests(unittest.TestCase):
    def test_deletes_authenticated_user_and_returns_no_content(self):
        delete_user = Mock()
        supabase_client = SimpleNamespace(
            auth=SimpleNamespace(
                admin=SimpleNamespace(delete_user=delete_user),
            ),
        )
        user = SimpleNamespace(id="user-uuid")

        with (
            patch.object(
                billing,
                "get_current_user",
                new=AsyncMock(return_value=user),
            ),
            patch.object(
                billing,
                "get_supabase_client",
                return_value=supabase_client,
            ),
        ):
            response = TestClient(app).delete(
                "/api/v1/me/account",
                headers={"Authorization": "Bearer session-token"},
            )

        self.assertEqual(response.status_code, 204)
        delete_user.assert_called_once_with("user-uuid")

    def test_does_not_delete_when_authentication_fails(self):
        delete_user = Mock()
        supabase_client = SimpleNamespace(
            auth=SimpleNamespace(
                admin=SimpleNamespace(delete_user=delete_user),
            ),
        )

        with (
            patch.object(
                billing,
                "get_current_user",
                new=AsyncMock(side_effect=HTTPException(status_code=401)),
            ),
            patch.object(
                billing,
                "get_supabase_client",
                return_value=supabase_client,
            ),
        ):
            response = TestClient(app).delete(
                "/api/v1/me/account",
                headers={"Authorization": "Bearer invalid-token"},
            )

        self.assertEqual(response.status_code, 401)
        delete_user.assert_not_called()


if __name__ == "__main__":
    unittest.main()
