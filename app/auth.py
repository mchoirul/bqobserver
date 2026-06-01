"""Minimal username/password gate for the dashboard (no extra dependencies).

Credentials live in config/auth.yaml:

    # enabled: true                 # optional; set false to bypass auth
    users:
      admin: "sha256:<hex>"         # hex = sha256(password), or sha256(pepper + password)

Generate / change a password hash:
    python -c "import hashlib;print('sha256:'+hashlib.sha256(b'NEWPASS').hexdigest())"

If config/auth.yaml is absent, auth is DISABLED (local dev) and a warning is shown — so on
Cloud Run the file is mounted from Secret Manager. Optional env BQO_AUTH_PEPPER is prepended
to the password before hashing (use the same value when generating the hash). Sessions live
in st.session_state (per browser session; no persistent cookie — re-login after a full
reload). This is deliberately simple "form auth"; for stronger access control front the
service with IAP.
"""
from __future__ import annotations

import hashlib
import hmac
import os
import pathlib

import streamlit as st
import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
AUTH_FILE = ROOT / "config" / "auth.yaml"


def _hash(password: str) -> str:
    pepper = os.environ.get("BQO_AUTH_PEPPER", "")
    return hashlib.sha256((pepper + password).encode()).hexdigest()


def _load_users() -> dict | None:
    """Return {user: stored_hash}, or None if auth is disabled / unconfigured."""
    if not AUTH_FILE.exists():
        return None
    cfg = yaml.safe_load(AUTH_FILE.read_text()) or {}
    if cfg.get("enabled") is False:
        return None
    return cfg.get("users") or {}


def _check(users: dict, user: str, password: str) -> bool:
    stored_hex = str(users.get(user, "")).split("sha256:", 1)[-1].strip()
    if not stored_hex:
        return False
    return hmac.compare_digest(_hash(password), stored_hex)


def require_login() -> str:
    """Block rendering until authenticated; return the username ('local' if auth disabled)."""
    users = _load_users()
    if users is None:
        st.sidebar.warning("⚠ auth disabled (no config/auth.yaml)")
        return "local"

    if st.session_state.get("auth_user"):
        user = st.session_state["auth_user"]
        if st.sidebar.button(f"Log out ({user})"):
            del st.session_state["auth_user"]
            st.rerun()
        return user

    st.title("bq-observatory")
    with st.form("login"):
        u = st.text_input("Username")
        p = st.text_input("Password", type="password")
        if st.form_submit_button("Sign in"):
            if _check(users, u, p):
                st.session_state["auth_user"] = u
                st.rerun()
            else:
                st.error("Invalid username or password")
    st.stop()
