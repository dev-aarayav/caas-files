import os

from typing import Any

from ldap3 import ALL, SUBTREE, Connection, Server
from ldap3.core.exceptions import LDAPException
from ldap3.utils.conv import escape_filter_chars


class LDAPClient:
    LDAP_USERNAME = "sys_caas_ldap"
    SERVER_URL = "corpadssl.intel.com:3269"

    def __init__(self):
        self.baseDN = 'DC={},DC=corp,DC=intel,DC=com'
        self.bindDN = f"CN={self.LDAP_USERNAME},OU=Generic-Account,OU=Resources,DC=amr,DC=corp,DC=intel,DC=com"
        
        self.ldap_password = os.getenv("LDAP_PASSWORD")
        if not self.ldap_password:
            raise RuntimeError("LDAP_PASSWORD environment variable is not set")

        self.ldap_bind()

    def ldap_bind(self):
        try:
            server = Server(self.SERVER_URL, get_info=ALL, use_ssl=True)
            self.connection = Connection(
                server,
                user=self.bindDN,
                password=self.ldap_password,
                auto_bind=True,
                raise_exceptions=True,
            )
            self.binded = True
        except LDAPException as exc:
            raise RuntimeError(f"LDAP bind failed: {exc}") from exc

    def ldap_unbind(self):
        if self.connection and self.binded:
            self.connection.unbind()
            self.binded = False

    def ldap_search(self, searchAttr, searchAttrValue, fields):
        fields_list = fields
        if isinstance(fields, str):
            fields_list = [field.strip() for field in fields.split(",") if field.strip()]

        if fields_list == ["all"]:
            fields_list = ["*"]

        response = {"found": "false"}
        escaped_value = escape_filter_chars(str(searchAttrValue))
        ldap_filter = f"({searchAttr}={escaped_value})"

        try:
            for region in ["amr", "ger", "gar", "ccr"]:
                base_dn = self.baseDN.format(region)
                self.connection.search(
                    search_base=base_dn,
                    search_filter=ldap_filter,
                    search_scope=SUBTREE,
                    attributes=fields_list,
                )
                if not self.connection.entries:
                    continue

                response["found"] = "true"
                attributes = self.connection.entries[0].entry_attributes_as_dict
                for key, value in attributes.items():
                    if isinstance(value, list):
                        response[key] = str(value[0]) if value else ""
                    else:
                        response[key] = str(value)
                return response
            return response
        except LDAPException as exc:
            response["error"] = "true"
            response["message"] = str(exc)
            return response

    def get_user_email(self, username: str, searchAttr: str = "cn") -> dict:
        # Keep caller-provided search attr first, then try AD user attrs when needed.
        attempted_attrs = [searchAttr]
        if searchAttr != "sAMAccountName":
            attempted_attrs.append("sAMAccountName")
        if searchAttr != "userPrincipalName":
            attempted_attrs.append("userPrincipalName")

        last_result: dict[str, str] = {"found": "false", "email": ""}
        for attr in attempted_attrs:
            result = self.ldap_search(attr, username, ["mail", "userPrincipalName"])
            if result.get("found") != "true":
                last_result = result
                continue

            email = result.get("mail") or result.get("userPrincipalName", "")
            if email:
                result["matched_by"] = attr
                return result

            last_result = result

        if "email" not in last_result:
            last_result["email"] = ""
        return last_result

    def log(self, *logline):
        for item in logline:
            print(item, end=" ")
        print("")
        self.logs.append(logline)


# if __name__ == "__main__":
#     client = LDAPClient()
#     print(client.get_user_email("chongwen"))
#     client.ldap_unbind()
