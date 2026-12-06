"""Lokale Testserver für die Integrationstests: FTP, FTPS (TLS erzwungen) und WebDAV (8081 mit, 8082 ohne Anmeldung).

Alle Server lauschen nur auf 127.0.0.1 und arbeiten in einem Wegwerf-Ordner. Zugangsdaten: dodo / dodo-test.
Start über Scripts/test-servers.sh – nicht direkt.
"""
import os
import sys
import multiprocessing

from cheroot import wsgi
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler, TLS_FTPHandler
from pyftpdlib.servers import FTPServer
from wsgidav.wsgidav_app import WsgiDAVApp

root, cert = sys.argv[1], sys.argv[2]
for name in ("ftp", "ftps", "webdav"):
    os.makedirs(os.path.join(root, name), exist_ok=True)


def ftp_server(port, folder, tls):
    # Eigener Prozess je Server und keine Threads: pyftpdlib wechselt beim Prüfen von Pfaden das Arbeitsverzeichnis
    # des ganzen Prozesses. Mit Threads landet es sonst in einem Ordner, den ein Test gerade gelöscht hat.
    os.chdir("/")
    authorizer = DummyAuthorizer()
    authorizer.add_user("dodo", "dodo-test", os.path.join(root, folder), perm="elradfmwMT")
    if not tls:
        authorizer.add_anonymous(os.path.join(root, folder), perm="elradfmwMT")  # zum Ausprobieren ohne Passwort
    handler = type("Handler", (TLS_FTPHandler if tls else FTPHandler,), {})
    handler.authorizer = authorizer
    handler.passive_ports = range(30000 + port % 1000 * 10, 30000 + port % 1000 * 10 + 50)
    if tls:
        handler.certfile = cert
        handler.tls_control_required = True   # ohne TLS keine Anmeldung
        handler.tls_data_required = True
    FTPServer(("127.0.0.1", port), handler).serve_forever()


if __name__ == "__main__":
    context = multiprocessing.get_context("fork")
    for arguments in ((2121, "ftp", False), (2122, "ftps", True)):
        context.Process(target=ftp_server, args=arguments, daemon=True).start()

    dav = WsgiDAVApp({
        "provider_mapping": {"/": os.path.join(root, "webdav")},
        "simple_dc": {"user_mapping": {"*": {"dodo": {"password": "dodo-test"}}}},
        "http_authenticator": {"accept_basic": True, "accept_digest": False, "default_to_digest": False},
        "verbose": 0,
        "logging": {"enable": False},
    })
    # Zweiter WebDAV-Server ohne Anmeldung (Port 8082) auf denselben Ordner.
    anonymous = WsgiDAVApp({
        "provider_mapping": {"/": os.path.join(root, "webdav")},
        "simple_dc": {"user_mapping": {"*": True}},
        "verbose": 0,
        "logging": {"enable": False},
    })
    open_web = wsgi.Server(("127.0.0.1", 8082), anonymous)
    import threading
    threading.Thread(target=open_web.start, daemon=True).start()
    web = wsgi.Server(("127.0.0.1", 8081), dav)
    print("bereit", flush=True)
    try:
        web.start()
    except KeyboardInterrupt:
        web.stop()
