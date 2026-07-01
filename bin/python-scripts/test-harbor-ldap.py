import os
import requests
import urllib3
from requests.auth import HTTPBasicAuth

# ---- IMPORT YOUR LDAP CLASS ----
from ldap_client import LDAPClient   # <-- adjust filename if needed

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

# ---------------- ENV ----------------
HARBOR_ENVIRONMENT = os.environ.get("HARBOR_ENVIRONMENT")
HARBOR_USERNAME = os.environ.get("HARBOR_USERNAME")
HARBOR_PASSWORD = os.environ.get("HARBOR_PASSWORD")

BASE_URL = f"https://{HARBOR_ENVIRONMENT}.caas.intel.com/api/v2.0"

PROJECT_NAME = "ags"   # <<< CHANGE THIS


# ---------------- HARBOR ----------------
def create_session():
    session = requests.Session()
    session.auth = HTTPBasicAuth(HARBOR_USERNAME, HARBOR_PASSWORD)
    session.verify = False
    session.headers.update({"Accept": "application/json"})
    return session


def api_get(session, path, params=None):
    r = session.get(f"{BASE_URL}{path}", params=params)
    r.raise_for_status()
    return r.json()


def get_project_by_name(session, name):
    projects = api_get(session, "/projects", params={"name": name})
    return projects[0] if projects else None


def get_members(session, project_id):
    return api_get(session, f"/projects/{project_id}/members")


# ---------------- MAIN ----------------
def main():
    if not all([HARBOR_ENVIRONMENT, HARBOR_USERNAME, HARBOR_PASSWORD]):
        print("Missing Harbor env vars")
        return

    # Harbor session
    session = create_session()

    # LDAP client
    ldap_client = LDAPClient()

    # Get project
    project = get_project_by_name(session, PROJECT_NAME)
    if not project:
        print(f"Project '{PROJECT_NAME}' not found")
        return

    print(f"\nPROJECT: {project['name']}\n")

    members = get_members(session, project["project_id"])

    if not members:
        print("No members found")
        return

    # Loop members
    for m in members:
        username = m.get("entity_name")
        role = m.get("role_name", "unknown")

        if not username:
            continue

        # Remove Harbor prefix
        clean_user = username[3:] if username.startswith("ad_") else username

        # LDAP lookup
        result = ldap_client.get_user_email(clean_user)

        if result.get("found") != "true":
            print(f"[WARNING] Harbor user not in LDAP: {username}")
            continue

        email = result.get("mail") or result.get("userPrincipalName") or "NOT FOUND"

        print(f"- {username} ({role}) -> {email}")

    ldap_client.ldap_unbind()


if __name__ == "__main__":
    main()

